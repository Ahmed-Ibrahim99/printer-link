import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../printer/device_id.dart';
import 'http_transport.dart';
import 'ipp_client.dart';
import 'network_printer.dart';

/// One DNS-SD service found on the network.
class ServiceRecord {
  ServiceRecord({required this.type, required this.instance, required this.host, required this.port, this.txt = const {}});
  final String type;
  final String instance;
  final String host;
  final int port;
  final Map<String, String> txt;
}

/// The phone's Wi-Fi connection.
class WifiState {
  const WifiState({required this.connected, this.ip, this.prefix = 24, this.hasInternet = true});
  final bool connected;
  final String? ip;
  final int prefix;

  /// False on a printer's own Wi-Fi Direct network.
  final bool hasInternet;

  static const none = WifiState(connected: false);
}

/// Android side of network discovery (NsdManager, ConnectivityManager).
abstract class NetPlatform {
  /// Browses DNS-SD service [types]; stops when the subscription is cancelled.
  Stream<ServiceRecord> browse(List<String> types);
  Future<WifiState> wifiState();

  /// Routes this app's sockets over Wi-Fi even when Wi-Fi has no internet
  /// (Wi-Fi Direct printers); [on] false restores the default.
  Future<void> preferWifi(bool on);
  Future<void> openWifiSettings();
}

class ChannelNetPlatform implements NetPlatform {
  static const _method = MethodChannel('printlink/net');
  static const _events = EventChannel('printlink/net_events');

  @override
  Stream<ServiceRecord> browse(List<String> types) {
    late StreamController<ServiceRecord> c;
    StreamSubscription<dynamic>? sub;
    c = StreamController<ServiceRecord>(
      onListen: () {
        sub = _events.receiveBroadcastStream({'types': types}).listen((e) {
          final m = e as Map<dynamic, dynamic>;
          if (m['type'] == 'error') return;
          final txt = <String, String>{};
          (m['txt'] as Map<dynamic, dynamic>? ?? const {}).forEach((k, v) => txt['$k'.toLowerCase()] = '$v');
          c.add(ServiceRecord(
            type: m['serviceType'] as String? ?? '',
            instance: m['name'] as String? ?? '',
            host: m['host'] as String? ?? '',
            port: (m['port'] as num?)?.toInt() ?? 0,
            txt: txt,
          ));
        }, onError: (Object e) {});
      },
      onCancel: () => sub?.cancel(),
    );
    return c.stream;
  }

  @override
  Future<WifiState> wifiState() async {
    try {
      final m = await _method.invokeMapMethod<String, dynamic>('wifiState');
      if (m == null) return WifiState.none;
      return WifiState(
        connected: m['connected'] == true,
        ip: m['ip'] as String?,
        prefix: (m['prefix'] as num?)?.toInt() ?? 24,
        hasInternet: m['internet'] != false,
      );
    } catch (_) {
      return WifiState.none;
    }
  }

  @override
  Future<void> preferWifi(bool on) async {
    try {
      await _method.invokeMethod('preferWifi', {'on': on});
    } catch (_) {}
  }

  @override
  Future<void> openWifiSettings() async {
    try {
      await _method.invokeMethod('openWifiSettings');
    } catch (_) {}
  }
}

/// Finds network printers and scanners: DNS-SD (Bonjour / mDNS) first, then
/// a quick probe of the local subnet for printers that don't advertise.
class PrinterDiscovery {
  PrinterDiscovery(this.platform, {this.subnetProbe = true, HttpTransport Function(String host, int port, bool tls)? http})
      : _http = http ?? ((h, p, tls) => NetHttpTransport(h, p, tls: tls));

  final NetPlatform platform;
  final bool subnetProbe;
  final HttpTransport Function(String host, int port, bool tls) _http;

  static const serviceTypes = ['_ipp._tcp', '_ipps._tcp', '_pdl-datastream._tcp', '_uscan._tcp', '_uscans._tcp'];

  /// Emits the growing list of printers found, then closes after [duration].
  Stream<List<NetworkPrinter>> search({Duration duration = const Duration(seconds: 15)}) {
    final found = <String, NetworkPrinter>{}; // by host
    final enriched = <String>{};
    late StreamController<List<NetworkPrinter>> out;
    StreamSubscription<ServiceRecord>? sub;
    Timer? stop;
    var closed = false;

    void emit() {
      if (closed) return;
      final list = found.values.toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      out.add(list);
    }

    void add(NetworkPrinter p) {
      final cur = found[p.host];
      found[p.host] = cur == null ? p : cur.merge(p);
      emit();
      if (!enriched.contains(p.host)) {
        enriched.add(p.host);
        // Ask the printer itself for its model, formats and scanner.
        Future<void>.delayed(const Duration(milliseconds: 1500), () async {
          if (closed) return;
          final e = await enrich(found[p.host]!);
          if (closed) return;
          found[p.host] = found[p.host]!.merge(e);
          emit();
        });
      }
    }

    Future<void> finish() async {
      if (closed) return;
      closed = true;
      stop?.cancel();
      await sub?.cancel();
      await out.close();
    }

    out = StreamController<List<NetworkPrinter>>(
      onListen: () async {
        await platform.preferWifi(true);
        emit();
        sub = platform.browse(serviceTypes).listen((r) {
          if (r.host.isEmpty || r.port <= 0) return;
          final p = NetworkPrinter.fromService(type: r.type, instance: r.instance, host: r.host, port: r.port, txt: r.txt);
          if (p != null) add(p);
        });
        stop = Timer(duration, finish);
        if (subnetProbe) {
          final wifi = await platform.wifiState();
          final ip = wifi.ip ?? await _localIp();
          if (ip != null && !closed) {
            await for (final p in probeSubnet(ip)) {
              if (closed) break;
              add(p);
            }
          }
        }
      },
      onCancel: finish,
    );
    return out.stream;
  }

  static Future<String?> _localIp() async {
    try {
      final ifs = await NetworkInterface.list(type: InternetAddressType.IPv4);
      for (final i in ifs) {
        if (!i.name.startsWith('wlan') && !i.name.startsWith('p2p') && !i.name.startsWith('eth')) continue;
        for (final a in i.addresses) {
          if (isPrivateIPv4(a.address)) return a.address;
        }
      }
    } catch (_) {}
    return null;
  }

  static bool isPrivateIPv4(String ip) {
    final p = ip.split('.').map(int.tryParse).toList();
    if (p.length != 4 || p.any((v) => v == null)) return false;
    final a = p[0]!, b = p[1]!;
    return a == 10 || (a == 172 && b >= 16 && b < 32) || (a == 192 && b == 168);
  }

  /// Tries the IPP (631) and RAW (9100) ports on every address of the /24
  /// network around [ip].
  Stream<NetworkPrinter> probeSubnet(String ip, {int concurrency = 48, Duration timeout = const Duration(milliseconds: 600)}) async* {
    final parts = ip.split('.');
    if (parts.length != 4) return;
    final prefix = parts.take(3).join('.');
    final me = int.tryParse(parts[3]);
    final hosts = [for (var i = 1; i < 255; i++) if (i != me) '$prefix.$i'];
    final results = StreamController<NetworkPrinter>();
    var next = 0;
    var running = 0;

    Future<bool> open(String h, int port) async {
      try {
        final s = await Socket.connect(h, port, timeout: timeout);
        s.destroy();
        return true;
      } catch (_) {
        return false;
      }
    }

    void pump() {
      while (running < concurrency && next < hosts.length) {
        final h = hosts[next++];
        running++;
        () async {
          final ipp = await open(h, 631);
          final raw = await open(h, 9100);
          if (ipp || raw) {
            results.add(NetworkPrinter(host: h, name: 'Printer at $h', ippPort: ipp ? 631 : null, rawPort: raw ? 9100 : null, lastSeen: DateTime.now()));
          }
          running--;
          if (next >= hosts.length && running == 0) {
            results.close();
          } else {
            pump();
          }
        }();
      }
    }

    pump();
    yield* results.stream;
  }

  /// Fills in model, formats, colour/duplex and the scanner by asking the
  /// device over IPP and eSCL.
  Future<NetworkPrinter> enrich(NetworkPrinter p) async {
    var r = p;
    if (p.ippPort != null) {
      final t = _http(p.host, p.ippPort!, p.ippTls);
      try {
        final paths = [p.ippPath, ...IppClient.commonPaths.where((x) => x != p.ippPath)];
        final hit = await IppClient.probe(t, scheme: p.ippTls ? 'ipps' : 'ipp', paths: paths, timeout: const Duration(seconds: 4));
        if (hit != null) {
          final (client, info) = hit;
          final dev = info.deviceId == null ? null : DeviceId.parse(info.deviceId!);
          final model = info.makeModel != 'IPP printer' ? info.makeModel : dev?.friendlyName;
          r = r.copyWith(
            ippPath: client.path,
            model: model,
            name: p.name.startsWith('Printer at ') ? (info.name != null && !info.name!.contains('/') ? (model ?? info.name) : model) : null,
            uuid: info.uuid?.replaceFirst('urn:uuid:', ''),
            formats: {...p.formats, ...info.formats}.toList(),
            color: info.colorSupported,
            duplex: info.duplexSupported,
            location: info.location,
          );
        } else if (p.rawPort != null) {
          r = NetworkPrinter.fromJson({...r.toJson()}..remove('ippPort'));
        }
      } catch (_) {
        // keep what DNS-SD told us
      } finally {
        t.close();
      }
    }
    if (r.esclPort == null) {
      final escl = await findEscl(r.host);
      if (escl != null) r = r.copyWith(esclPort: escl.$1, esclPath: escl.$2, esclTls: escl.$3);
    }
    return r;
  }

  /// Looks for an eSCL scanner on the usual ports.
  Future<(int, String, bool)?> findEscl(String host) async {
    for (final (port, tls) in const [(80, false), (8080, false), (443, true)]) {
      final t = _http(host, port, tls);
      try {
        final reply = await t.request('GET', '/eSCL/ScannerCapabilities', timeout: const Duration(seconds: 3));
        if (reply.status == 200 && reply.text.contains('ScannerCapabilities')) return (port, '/eSCL', tls);
      } catch (_) {
        // not there
      } finally {
        t.close();
      }
    }
    return null;
  }

  /// Checks a printer typed in by the user. Tries IPP, IPPS and RAW.
  Future<NetworkPrinter?> checkAddress(String host, {String protocol = 'auto', String? name}) async {
    host = host.trim();
    NetworkPrinter? found;
    if (protocol == 'auto' || protocol == 'ipp' || protocol == 'ipps') {
      final tries = <(int, bool)>[
        if (protocol != 'ipps') (631, false),
        if (protocol != 'ipp') (443, true),
        if (protocol != 'ipp') (631, true),
        if (protocol == 'auto') (80, false),
      ];
      for (final (port, tls) in tries) {
        final t = _http(host, port, tls);
        try {
          final hit = await IppClient.probe(t, scheme: tls ? 'ipps' : 'ipp', timeout: const Duration(seconds: 5));
          if (hit != null) {
            final (client, info) = hit;
            found = NetworkPrinter(
              host: host,
              name: name?.trim().isNotEmpty == true ? name!.trim() : info.makeModel,
              model: info.makeModel,
              ippPort: port,
              ippTls: tls,
              ippPath: client.path,
              uuid: info.uuid?.replaceFirst('urn:uuid:', ''),
              formats: info.formats,
              color: info.colorSupported,
              duplex: info.duplexSupported,
              location: info.location,
              manual: true,
              lastSeen: DateTime.now(),
            );
            break;
          }
        } on NetworkUnreachable {
          continue;
        } on IppHttpError {
          continue;
        } catch (_) {
          continue;
        } finally {
          t.close();
        }
      }
    }
    if (protocol == 'auto' || protocol == 'raw') {
      try {
        final s = await Socket.connect(host, 9100, timeout: const Duration(seconds: 4));
        s.destroy();
        found = (found ?? NetworkPrinter(host: host, name: name?.trim().isNotEmpty == true ? name!.trim() : 'Printer at $host', manual: true, lastSeen: DateTime.now()))
            .copyWith(rawPort: 9100);
      } catch (_) {}
    }
    if (found == null) return null;
    if (found.esclPort == null) {
      final escl = await findEscl(host);
      if (escl != null) found = found.copyWith(esclPort: escl.$1, esclPath: escl.$2, esclTls: escl.$3);
    }
    return found;
  }
}
