import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../net/discovery.dart';
import '../net/http_transport.dart';
import '../net/ipp_client.dart';
import '../net/network_printer.dart';
import '../scan/escl_scanner.dart';
import 'device_id.dart';
import 'drivers/driver.dart';
import 'ipp.dart';
import 'pjl_status.dart';
import 'usb_printer.dart';

enum ConnState {
  /// Looking for USB devices.
  searching,

  /// Nothing plugged in.
  noDevice,

  /// A printer is attached but Android permission was not granted yet.
  needsPermission,

  /// Opening the device.
  connecting,

  /// Connected and idle.
  ready,

  /// A job is being sent.
  busy,

  /// HP device attached without a printer interface (Smart Install CD-ROM mode).
  smartInstall,

  /// Something went wrong; see [PrinterController.error].
  error,
}

/// How the current printer is attached.
enum LinkKind { usb, network }

/// An eSCL scanner endpoint (network or IPP-over-USB).
class EsclEndpoint {
  EsclEndpoint(this.http, this.base);
  final HttpTransport http;
  final String base;
  EsclScanner scanner() => EsclScanner(http, base: base);
}

typedef RawConnect = Future<Socket> Function(String host, int port);

/// Owns the connection to the printer (USB or network) and exposes its
/// state to the UI.
class PrinterController extends ChangeNotifier {
  PrinterController(
    this.api, {
    this.driverOverride,
    this.netPlatform,
    this.defaultNetwork,
    this.onNetworkConnected,
    HttpTransport Function(String host, int port, bool tls)? httpFactory,
    RawConnect? rawConnect,
  }) : _httpFactory = httpFactory ?? ((h, p, tls) => NetHttpTransport(h, p, tls: tls)),
       _rawConnect = rawConnect ?? ((h, p) => Socket.connect(h, p, timeout: const Duration(seconds: 8)));

  final UsbPrinterApi api;

  /// Returns the user's manual driver choice for a printer ([overrideKey]).
  final String? Function(String key)? driverOverride;
  final NetPlatform? netPlatform;

  /// The saved Wi-Fi printer to use when no USB printer is plugged in.
  final NetworkPrinter? Function()? defaultNetwork;

  /// Called with fresher details after a network printer connected.
  final void Function(NetworkPrinter p)? onNetworkConnected;
  final HttpTransport Function(String host, int port, bool tls) _httpFactory;
  final RawConnect _rawConnect;

  LinkKind kind = LinkKind.usb;

  /// The Wi-Fi printer in use (when [kind] is network).
  NetworkPrinter? network;
  HttpTransport? _http;
  IppClient? _ipp;
  Socket? _raw;
  Timer? _netPoll;
  int _netFailures = 0;

  /// eSCL scanner of the connected device, if any.
  EsclEndpoint? escl;
  HttpTransport? _esclHttp;

  /// Language used for the connected printer.
  PrinterDriver driver = driverById('zjs');

  /// Driver the app picked by itself (null = could not tell).
  String? detectedDriverId;

  /// True when [driver] came from the user's manual choice.
  bool driverIsManual = false;

  /// Capabilities reported over IPP (only with the IPP transport).
  IppPrinterInfo? ipp;
  bool ippChannel = false;

  ConnState state = ConnState.searching;
  UsbDeviceInfo? device;
  DeviceId? deviceId;
  PortStatus? port;
  PjlStatus? lastStatus;
  String? error;
  bool bidirectional = false;
  final List<String> log = [];

  StreamSubscription<UsbEvent>? _sub;
  Timer? _poll;
  bool _connecting = false;
  bool _askedPermissionFor = false;
  bool _disposed = false;

  bool get isReady => state == ConnState.ready;
  bool get isConnected => state == ConnState.ready || state == ConnState.busy;
  bool get isNetwork => kind == LinkKind.network;

  /// Key for the per-printer language choice: "VID:PID" or the network id.
  String? get overrideKey => isNetwork ? network?.id : device?.vidPid;

  String get displayName {
    if (isNetwork && network != null) {
      final n = network!;
      if (n.manual) return n.name;
      return ipp?.makeModel ?? n.model ?? n.name;
    }
    final n = deviceId?.friendlyName;
    if (n != null && n != 'USB printer') return n;
    final m = ipp?.makeModel;
    if (m != null) return m;
    return device?.label ?? 'USB printer';
  }

  /// "USB", "Wi‑Fi" or "Wi‑Fi Direct".
  String get linkName => !isNetwork
      ? 'USB'
      : (network?.direct ?? false)
      ? 'Wi‑Fi Direct'
      : 'Wi‑Fi';

  /// "USB · 03F0:002A", "Wi‑Fi · 192.168.1.34".
  String get connectionLabel {
    if (isNetwork && network != null) return '$linkName · ${network!.host}';
    final d = device;
    return d == null ? 'USB' : 'USB · ${d.vidPid}';
  }

  /// The connected device has a Canon PIXMA scanner over USB.
  bool get canScanPixma => isConnected && !isNetwork && (device?.hasScanner ?? false) && (device?.isCanon ?? false);

  /// The connected device has a scanner this app can drive.
  bool get canScan => isConnected && (canScanPixma || escl != null);

  bool get supportsColor => driver.supportsColor && (ipp == null || ipp!.colorSupported);

  bool get supportsDuplex => driver.transport == PrintTransport.ipp && (ipp?.duplexSupported ?? false);

  /// printer-uri for IPP requests.
  String get ippUri => _ipp?.uri ?? 'ipp://localhost/ipp/print';

  /// Human readable status line for the UI.
  String get statusText {
    switch (state) {
      case ConnState.searching:
        return 'Searching…';
      case ConnState.noDevice:
        return 'Not connected';
      case ConnState.needsPermission:
        return 'Allow USB access';
      case ConnState.connecting:
        return 'Connecting…';
      case ConnState.busy:
        return 'Printing';
      case ConnState.smartInstall:
        return 'Smart Install mode';
      case ConnState.error:
        return isNetwork ? 'Not responding' : 'Connection problem';
      case ConnState.ready:
        final s = lastStatus;
        if (port?.paperEmpty == true) return 'Load paper';
        final alert = ipp?.alerts.where((a) => a.severe).firstOrNull;
        if (alert != null) return alert.text;
        if (s != null && s.condition != PjlCondition.ready && s.condition != PjlCondition.unknown) {
          return s.friendly;
        }
        return 'Ready';
    }
  }

  /// True when the printer reports a problem the user must fix.
  bool get hasAttention {
    if (port?.paperEmpty == true) return true;
    if (ipp?.alerts.any((a) => a.severe) ?? false) return true;
    final c = lastStatus?.condition;
    return c == PjlCondition.paperOut ||
        c == PjlCondition.paperJam ||
        c == PjlCondition.doorOpen ||
        c == PjlCondition.error;
  }

  void _log(String s) {
    log.add('${DateTime.now().toIso8601String().substring(11, 19)}  $s');
    if (log.length > 200) log.removeAt(0);
  }

  void _set(ConnState s, {String? err}) {
    state = s;
    error = err;
    if (!_disposed) notifyListeners();
  }

  Future<void> start() async {
    _sub ??= api.events.listen(_onEvent, onError: (Object e) => _log('event error: $e'));
    await refresh();
  }

  void _onEvent(UsbEvent e) {
    switch (e) {
      case UsbAttached(:final device):
        _log('attached ${device.label} ${device.vidPid}');
        _askedPermissionFor = false;
        refresh();
      case UsbDetached(:final name):
        _log('detached $name');
        if (!isNetwork && device?.name == name) {
          _stopPolling();
          device = null;
          deviceId = null;
          port = null;
          lastStatus = null;
          _closeEscl();
          _set(ConnState.noDevice);
          // fall back to the saved Wi-Fi printer
          if (defaultNetwork?.call() != null) refresh(askPermission: false);
        }
      case UsbPermission(:final name, :final granted):
        _log('permission $name: $granted');
        if (granted && device?.name == name && !isConnected) connect();
        if (!granted && device?.name == name) _set(ConnState.needsPermission);
      case UsbStatusText(:final text):
        final st = PjlStatus.parse(text);
        if (st != null) {
          lastStatus = st;
          _log('status ${st.code ?? ''} ${st.display ?? ''}'.trim());
          if (!_disposed) notifyListeners();
        }
    }
  }

  /// Looks for a USB printer and connects to it; without one, connects to
  /// the default Wi-Fi printer (if any).
  Future<void> refresh({bool askPermission = true}) async {
    if (_connecting || state == ConnState.busy) return;
    final keepNetwork = isNetwork && (state == ConnState.ready || state == ConnState.connecting);
    if (state != ConnState.ready) _set(ConnState.searching);
    List<UsbDeviceInfo> devices;
    try {
      devices = await api.listDevices();
    } catch (e) {
      devices = const [];
      if (defaultNetwork?.call() == null && !isNetwork) {
        _set(ConnState.error, err: 'USB is not available on this phone ($e)');
        return;
      }
    }
    final printers = devices.where((d) => d.isPrinter).toList()..sort((a, b) => (b.isHp ? 1 : 0) - (a.isHp ? 1 : 0));
    if (printers.isEmpty) {
      final hp = devices.where((d) => d.isHp && d.hasMassStorage).toList();
      if (hp.isNotEmpty) {
        _closeNetwork();
        kind = LinkKind.usb;
        device = hp.first;
        _set(ConnState.smartInstall);
        return;
      }
      if (keepNetwork) {
        if (state != ConnState.ready && !_disposed) _set(ConnState.ready);
        return;
      }
      final net = isNetwork && network != null ? network : defaultNetwork?.call();
      if (net != null) {
        await connectNetwork(net);
        return;
      }
      kind = LinkKind.usb;
      device = null;
      deviceId = null;
      _set(ConnState.noDevice);
      return;
    }
    final d = printers.first;
    if (!isNetwork && isConnected && device?.name == d.name) {
      if (!_disposed) notifyListeners();
      return;
    }
    // A USB printer was plugged in: it takes over from Wi-Fi.
    if (isNetwork) {
      _closeNetwork();
      kind = LinkKind.usb;
      network = null;
      ipp = null;
    }
    device = d;
    if (d.hasPermission) {
      await connect();
    } else {
      _set(ConnState.needsPermission);
      if (askPermission && !_askedPermissionFor) {
        _askedPermissionFor = true;
        await connect();
      }
    }
  }

  /// Picks the language for the device and reports whether it is a manual
  /// choice.
  void _chooseDriver(String? detected) {
    detectedDriverId = detected;
    final key = overrideKey;
    final manual = key == null ? null : driverOverride?.call(key);
    driverIsManual = manual != null;
    driver = driverById(manual ?? detected ?? 'pcl');
    _log(
      'driver ${driver.id}${driverIsManual
          ? ' (manual)'
          : detected == null
          ? ' (guess)'
          : ''}',
    );
  }

  /// Requests permission if needed and opens the USB printer.
  Future<bool> connect() async {
    if (isNetwork) {
      final n = network;
      return n == null ? false : connectNetwork(n);
    }
    final d = device;
    if (d == null) {
      await refresh(askPermission: false);
      if (device == null || isNetwork) return isConnected;
      return connect();
    }
    if (_connecting) return false;
    _connecting = true;
    try {
      if (!d.hasPermission) {
        _set(ConnState.needsPermission);
        final ok = await api.requestPermission(d.name);
        if (!ok) {
          _set(ConnState.needsPermission);
          return false;
        }
      }
      _set(ConnState.connecting);
      _closeEscl();
      var info = await api.open(d.name);
      bidirectional = info['bidirectional'] == true;
      ippChannel = info['ipp'] == true;
      final raw = (info['deviceId'] as String?) ?? await api.getDeviceId();
      deviceId = DeviceId.parse(raw);
      final dev = info['device'];
      if (dev is Map) device = UsbDeviceInfo.fromMap(dev);
      final cur = device ?? d;
      _log('opened ${deviceId?.model ?? d.label} (${cur.vidPid})');

      _chooseDriver(detectDriver(DeviceFacts(deviceId: deviceId!, vendorId: cur.vendorId, hasIppUsb: cur.hasIppUsb)));

      // Switch interface when the driver needs the other channel.
      ipp = null;
      if (driver.transport == PrintTransport.ipp && !ippChannel && cur.hasIppUsb) {
        info = await api.open(d.name, mode: 'ipp');
        ippChannel = info['ipp'] == true;
      } else if (driver.transport == PrintTransport.raw && ippChannel && cur.hasRawPrinter) {
        info = await api.open(d.name);
        ippChannel = info['ipp'] == true;
      }
      _http = ippChannel ? UsbHttpTransport(api) : null;
      _ipp = ippChannel ? IppClient(_http!, path: '/ipp/print', uri: 'ipp://localhost/ipp/print') : null;
      if (driver.transport == PrintTransport.ipp) {
        if (!ippChannel) throw StateError('This printer has no IPP-over-USB interface');
        ipp = await _ipp!.attributes(timeout: const Duration(seconds: 30));
        _log('ipp: ${ipp!.makeModel}, formats ${ipp!.formats.join(',')}');
        if (ipp!.bestFormat == null) {
          throw StateError(
            'The printer accepts none of the formats PrintLink can send '
            '(${ipp!.formats.join(', ')})',
          );
        }
      } else {
        await _readPort();
      }
      if (ippChannel) await _probeUsbEscl();
      _set(ConnState.ready);
      if (!ippChannel) _startPolling();
      return true;
    } catch (e) {
      _log('connect failed: $e');
      _set(ConnState.error, err: _clean(e));
      return false;
    } finally {
      _connecting = false;
    }
  }

  /// IPP-USB devices usually expose their scanner as eSCL on the same channel.
  Future<void> _probeUsbEscl() async {
    try {
      final r = await _http!.request('GET', '/eSCL/ScannerCapabilities', timeout: const Duration(seconds: 8));
      if (r.status == 200 && r.text.contains('ScannerCapabilities')) {
        escl = EsclEndpoint(_http!, '/eSCL');
        _log('eSCL scanner over USB');
      }
    } catch (e) {
      _log('no eSCL over USB ($e)');
    }
  }

  /// Connects to a Wi-Fi (network) printer.
  Future<bool> connectNetwork(NetworkPrinter p) async {
    if (_connecting || state == ConnState.busy) return false;
    _connecting = true;
    try {
      _stopPolling();
      if (!isNetwork) {
        try {
          await api.close();
        } catch (_) {}
      }
      _closeNetwork();
      kind = LinkKind.network;
      network = p;
      device = null;
      deviceId = null;
      port = null;
      lastStatus = null;
      ipp = null;
      ippChannel = false;
      bidirectional = true;
      _set(ConnState.connecting);
      await netPlatform?.preferWifi(true);
      _log('connecting to ${p.name} at ${p.host} (ipp ${p.ippPort}, raw ${p.rawPort}, escl ${p.esclPort})');

      var cur = p;
      if (p.hasIpp) {
        final t = _httpFactory(p.host, p.ippPort!, p.ippTls);
        _http = t;
        try {
          final c = IppClient(t, path: p.ippPath, uri: p.ippUri);
          ipp = await c.attributes();
          _ipp = c;
        } on IppHttpError catch (e) {
          if (e.status == 426) rethrow;
          final hit = await IppClient.probe(t, scheme: p.ippTls ? 'ipps' : 'ipp');
          if (hit != null) {
            _ipp = hit.$1;
            ipp = hit.$2;
            cur = cur.copyWith(ippPath: hit.$1.path);
          }
        } on FormatException {
          // not IPP after all
        } on NetworkUnreachable {
          if (!p.hasRaw) rethrow;
        }
        if (ipp != null) {
          _log('ipp: ${ipp!.makeModel}, formats ${ipp!.formats.join(',')}');
          if (ipp!.deviceId != null) deviceId = DeviceId.parse(ipp!.deviceId);
          cur = cur.withIpp(ipp!);
        }
      }
      network = cur;

      // Language: IPP when the printer takes one of our raster formats,
      // otherwise a page description language over port 9100.
      String? detected;
      if (ipp?.bestFormat != null) {
        detected = 'ipp';
      } else if (cur.hasRaw) {
        detected = deviceId == null ? null : detectDriver(DeviceFacts(deviceId: deviceId!, vendorId: 0));
        if (detected == 'ipp') detected = null;
        detected ??= _driverFromFormats(cur.formats);
      }
      if (detected == null && !cur.hasRaw) {
        if (ipp == null) throw StateError('${cur.name} does not answer over IPP');
        throw StateError('The printer accepts none of the formats PrintLink can send (${ipp!.formats.join(', ')})');
      }
      _chooseDriver(detected);
      if (driver.transport == PrintTransport.ipp && ipp?.bestFormat == null) {
        if (ipp == null) throw StateError('${cur.name} does not answer over IPP');
        throw StateError('The printer accepts none of the formats PrintLink can send (${ipp!.formats.join(', ')})');
      }
      if (driver.transport == PrintTransport.raw) {
        if (!cur.hasRaw) throw StateError('This printer has no raw (port 9100) printing; choose Driverless (IPP)');
        if (ipp == null) {
          // make sure something listens there
          final s = await _rawConnect(cur.host, cur.rawPort!);
          s.destroy();
        }
      }
      if (cur.hasScanner) {
        _esclHttp = _httpFactory(cur.host, cur.esclPort!, cur.esclTls);
        escl = EsclEndpoint(_esclHttp!, cur.esclPath);
      }
      _netFailures = 0;
      _set(ConnState.ready);
      _startNetPolling();
      onNetworkConnected?.call(cur.copyWith(lastSeen: DateTime.now()));
      return true;
    } catch (e) {
      _log('network connect failed: $e');
      _set(ConnState.error, err: _clean(e));
      _startNetPolling();
      return false;
    } finally {
      _connecting = false;
    }
  }

  static String? _driverFromFormats(List<String> f) {
    final s = f.map((e) => e.toLowerCase()).toList();
    if (s.any((x) => x.contains('pcl'))) return 'pcl';
    if (s.any((x) => x.contains('postscript'))) return 'ps';
    return null;
  }

  void _startNetPolling() {
    _netPoll?.cancel();
    _netPoll = Timer.periodic(const Duration(seconds: 15), (_) => pollNetwork());
  }

  /// Refreshes the network printer's status (paper, ink, reachability).
  Future<void> pollNetwork() async {
    if (!isNetwork || _connecting || state == ConnState.busy) return;
    final n = network;
    if (n == null) return;
    if (state == ConnState.error) {
      await connectNetwork(n);
      return;
    }
    final c = _ipp;
    if (c == null || state != ConnState.ready) return;
    try {
      ipp = await c.attributes(timeout: const Duration(seconds: 6));
      _netFailures = 0;
      if (!_disposed) notifyListeners();
    } catch (e) {
      if (++_netFailures >= 2) _set(ConnState.error, err: 'The printer is not responding');
    }
  }

  String _clean(Object e) {
    if (e is StateError) return e.message;
    if (e is NetworkUnreachable) return e.message;
    if (e is SocketException) return 'Can\'t reach the printer (${e.osError?.message ?? e.message})';
    final s = e.toString();
    final m = RegExp(r'PlatformException\([^,]*, ([^,]*)').firstMatch(s);
    return m?.group(1) ?? s;
  }

  Future<void> _readPort() async {
    try {
      final v = await api.getPortStatus();
      port = v == null ? null : PortStatus(v);
    } catch (_) {
      port = null;
    }
  }

  void _startPolling() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 5), (_) async {
      if (state != ConnState.ready || isNetwork) return;
      final before = port?.value;
      await _readPort();
      if (port?.value != before && !_disposed) notifyListeners();
    });
  }

  void _stopPolling() {
    _poll?.cancel();
    _poll = null;
  }

  /// Marks the printer busy for the duration of [body]. Network raw jobs
  /// get one socket per job: closing it tells the printer the job ended.
  Future<T> runJob<T>(Future<T> Function() body) async {
    if (!isReady) throw StateError('Printer is not ready');
    _set(ConnState.busy);
    final rawNet = isNetwork && driver.transport == PrintTransport.raw;
    try {
      if (rawNet) {
        final n = network!;
        try {
          _raw = await _rawConnect(n.host, n.rawPort ?? 9100);
        } on SocketException catch (e) {
          throw NetworkUnreachable('Can\'t reach the printer (${e.osError?.message ?? e.message})');
        }
      }
      final r = await body();
      if (rawNet) {
        final s = _raw;
        _raw = null;
        await s?.flush();
        await s?.close();
      }
      return r;
    } finally {
      _raw?.destroy();
      _raw = null;
      if (state == ConnState.busy) _set(ConnState.ready);
    }
  }

  /// Sends raw job bytes (USB bulk OUT or the network socket).
  Future<int> write(Uint8List data) async {
    if (isNetwork) {
      final s = _raw;
      if (s == null) throw NetworkUnreachable('The connection to the printer was closed');
      try {
        s.add(data);
        await s.flush().timeout(const Duration(minutes: 2));
      } on SocketException catch (e) {
        throw NetworkUnreachable('Lost the connection to the printer (${e.osError?.message ?? e.message})');
      } on TimeoutException {
        throw NetworkUnreachable('The printer stopped accepting data');
      }
      return data.length;
    }
    return api.write(data);
  }

  /// Sends one IPP request (and document) and decodes the reply.
  Future<IppResponse> ippExchange(
    Uint8List request, {
    List<Uint8List> document = const [],
    void Function(int sent, int total)? onProgress,
  }) async {
    final c = _ipp;
    if (c == null) throw StateError('This printer has no IPP connection');
    return c.send(request, document: document, onProgress: onProgress, timeout: const Duration(minutes: 3));
  }

  int nextIppRequestId() => _ipp?.nextId() ?? 1;

  /// Applies a new manual/automatic language choice and reconnects.
  Future<void> applyDriverChoice() async {
    if (isNetwork) {
      final n = network;
      if (n != null) await connectNetwork(n);
      return;
    }
    if (device == null) return;
    await disconnect();
    await refresh();
  }

  Future<void> abort() async {
    if (isNetwork) {
      _raw?.destroy();
      _raw = null;
      _http?.abort();
      return;
    }
    try {
      await api.cancelWrite();
    } catch (_) {}
    try {
      await api.softReset();
    } catch (_) {}
  }

  Future<bool> ejectSmartInstall() async {
    final d = device;
    if (d == null) return false;
    if (!d.hasPermission) {
      final ok = await api.requestPermission(d.name);
      if (!ok) return false;
    }
    final ok = await api.ejectSmartInstall(d.name);
    _log('smart install eject: $ok');
    return ok;
  }

  void _closeEscl() {
    if (_esclHttp != null) _esclHttp!.close();
    _esclHttp = null;
    escl = null;
  }

  void _closeNetwork() {
    _netPoll?.cancel();
    _netPoll = null;
    _raw?.destroy();
    _raw = null;
    _http?.close();
    _http = null;
    _ipp = null;
    _closeEscl();
  }

  /// Stops using the Wi-Fi printer (it stays saved).
  Future<void> disconnectNetwork() async {
    _closeNetwork();
    network = null;
    ipp = null;
    kind = LinkKind.usb;
    _set(ConnState.noDevice);
    await netPlatform?.preferWifi(false);
  }

  Future<void> disconnect() async {
    _stopPolling();
    if (isNetwork) {
      _closeNetwork();
    } else {
      _closeEscl();
      _http = null;
      _ipp = null;
      try {
        await api.close();
      } catch (_) {}
    }
    _set(ConnState.noDevice);
  }

  @override
  void dispose() {
    _disposed = true;
    _stopPolling();
    _closeNetwork();
    _sub?.cancel();
    super.dispose();
  }
}
