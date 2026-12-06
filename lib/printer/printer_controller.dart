import 'dart:async';

import 'package:flutter/foundation.dart';

import 'device_id.dart';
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

/// Owns the USB connection to the printer and exposes its state to the UI.
class PrinterController extends ChangeNotifier {
  PrinterController(this.api);

  final UsbPrinterApi api;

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

  String get displayName =>
      deviceId?.friendlyName ?? device?.label ?? 'HP LaserJet P1102';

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
        return 'Connection problem';
      case ConnState.ready:
        final s = lastStatus;
        if (port?.paperEmpty == true) return 'Load paper';
        if (s != null && s.condition != PjlCondition.ready && s.condition != PjlCondition.unknown) {
          return s.friendly;
        }
        return 'Ready';
    }
  }

  /// True when the printer reports a problem the user must fix.
  bool get hasAttention {
    if (port?.paperEmpty == true) return true;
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
        if (device?.name == name) {
          _stopPolling();
          device = null;
          deviceId = null;
          port = null;
          lastStatus = null;
          _set(ConnState.noDevice);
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

  /// Scans USB devices and connects to a printer when possible.
  Future<void> refresh({bool askPermission = true}) async {
    if (_connecting || state == ConnState.busy) return;
    if (state != ConnState.ready) _set(ConnState.searching);
    List<UsbDeviceInfo> devices;
    try {
      devices = await api.listDevices();
    } catch (e) {
      _set(ConnState.error, err: 'USB is not available on this phone ($e)');
      return;
    }
    final printers = devices.where((d) => d.isPrinter).toList()
      ..sort((a, b) => (b.isHp ? 1 : 0) - (a.isHp ? 1 : 0));
    if (printers.isEmpty) {
      final hp = devices.where((d) => d.isHp && d.hasMassStorage).toList();
      if (hp.isNotEmpty) {
        device = hp.first;
        _set(ConnState.smartInstall);
      } else {
        device = null;
        deviceId = null;
        _set(ConnState.noDevice);
      }
      return;
    }
    final d = printers.first;
    if (isConnected && device?.name == d.name) {
      if (!_disposed) notifyListeners();
      return;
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

  /// Requests permission if needed and opens the printer.
  Future<bool> connect() async {
    final d = device;
    if (d == null) {
      await refresh(askPermission: false);
      if (device == null) return false;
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
      final info = await api.open(d.name);
      bidirectional = info['bidirectional'] == true;
      final raw = (info['deviceId'] as String?) ?? await api.getDeviceId();
      deviceId = DeviceId.parse(raw);
      final dev = info['device'];
      if (dev is Map) device = UsbDeviceInfo.fromMap(dev);
      _log('opened ${deviceId?.model ?? d.label}');
      await _readPort();
      _set(ConnState.ready);
      _startPolling();
      return true;
    } catch (e) {
      _log('connect failed: $e');
      _set(ConnState.error, err: _clean(e));
      return false;
    } finally {
      _connecting = false;
    }
  }

  String _clean(Object e) {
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
      if (state != ConnState.ready) return;
      final before = port?.value;
      await _readPort();
      if (port?.value != before && !_disposed) notifyListeners();
    });
  }

  void _stopPolling() {
    _poll?.cancel();
    _poll = null;
  }

  /// Marks the printer busy for the duration of [body].
  Future<T> runJob<T>(Future<T> Function() body) async {
    if (!isReady) throw StateError('Printer is not ready');
    _set(ConnState.busy);
    try {
      return await body();
    } finally {
      if (state == ConnState.busy) _set(ConnState.ready);
    }
  }

  Future<int> write(Uint8List data) => api.write(data);

  Future<void> abort() async {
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

  Future<void> disconnect() async {
    _stopPolling();
    try {
      await api.close();
    } catch (_) {}
    _set(ConnState.noDevice);
  }

  @override
  void dispose() {
    _disposed = true;
    _stopPolling();
    _sub?.cancel();
    super.dispose();
  }
}
