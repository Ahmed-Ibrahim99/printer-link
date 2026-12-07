import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import 'usb_printer.dart';

/// Simulated HP LaserJet P1102 used for emulator testing
/// (`--dart-define=PRINTLINK_FAKE_PRINTER=true`). Every job is saved to
/// `<app documents>/fake_printer/job_N.zjs` so it can be inspected.
class FakeUsbPrinterApi implements UsbPrinterApi {
  FakeUsbPrinterApi({this.bytesPerSecond = 400 * 1024, this.attached = true});

  final int bytesPerSecond;
  bool attached;
  bool _permission = false;
  bool _open = false;
  bool _cancel = false;
  // Closed in _finishJob / close.
  // ignore: close_sinks
  IOSink? _sink;
  int _jobNo = 0;
  // Lives as long as the app (one fake printer per process).
  // ignore: close_sinks
  final _events = StreamController<UsbEvent>.broadcast();
  final List<int> _pending = [];

  static const _name = '/dev/bus/usb/001/002';
  static const deviceIdString =
      'MFG:Hewlett-Packard;MDL:HP LaserJet Professional P1102;CMD:ZJS,PJL,ACL;CLS:PRINTER;'
      'DES:HP LaserJet Professional P1102;FWVER:20100902;';

  UsbDeviceInfo get _info => UsbDeviceInfo(
    name: _name,
    vendorId: 0x03f0,
    productId: 0x002a,
    manufacturer: 'Hewlett-Packard',
    product: 'HP LaserJet Professional P1102',
    serial: 'SIM0001',
    hasPermission: _permission,
    isPrinter: true,
    hasMassStorage: false,
  );

  @override
  Stream<UsbEvent> get events => _events.stream;

  @override
  Future<List<UsbDeviceInfo>> listDevices() async => attached ? [_info] : [];

  @override
  Future<bool> requestPermission(String name) async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    _permission = true;
    _events.add(UsbPermission(name, true));
    return true;
  }

  @override
  Future<Map<String, dynamic>> open(String name, {String mode = 'raw'}) async {
    if (!_permission) throw StateError('No permission');
    _open = true;
    return {
      'device': {
        'name': _name,
        'vendorId': 0x03f0,
        'productId': 0x002a,
        'manufacturer': 'Hewlett-Packard',
        'product': 'HP LaserJet Professional P1102',
        'hasPermission': true,
        'isPrinter': true,
        'hasMassStorage': false,
      },
      'bidirectional': true,
      'deviceId': deviceIdString,
    };
  }

  @override
  Future<void> close() async {
    _open = false;
    await _finishJob();
  }

  @override
  Future<String?> getDeviceId() async => deviceIdString;

  @override
  Future<int?> getPortStatus() async => 0x18; // selected, no error

  @override
  Future<bool> softReset() async {
    await _finishJob();
    return true;
  }

  Future<void> _finishJob() async {
    final s = _sink;
    _sink = null;
    if (s != null) {
      await s.flush();
      await s.close();
    }
  }

  @override
  Future<int> write(Uint8List data, {int timeoutMs = 120000}) async {
    if (!_open) throw UsbWriteException('DISCONNECTED', 'Not open', 0);
    _cancel = false;
    if (_sink == null) {
      final dir = Directory('${(await getApplicationDocumentsDirectory()).path}/fake_printer');
      await dir.create(recursive: true);
      _jobNo++;
      _sink = File('${dir.path}/job_$_jobNo.zjs').openWrite();
      _events.add(UsbStatusText('@PJL USTATUS DEVICE\r\nCODE=10023\r\nDISPLAY="Printing"\r\nONLINE=TRUE\r\n'));
    }
    // simulate USB throughput
    final ms = (data.length * 1000 / bytesPerSecond).round();
    await Future<void>.delayed(Duration(milliseconds: ms));
    if (_cancel) throw UsbWriteException('CANCELLED', 'Cancelled', 0);
    _sink!.add(data);
    _pending.addAll(data.length > 64 ? data.sublist(data.length - 64) : data);
    if (_pending.length > 128) _pending.removeRange(0, _pending.length - 128);
    // end of job: "@PJL EOJ\n\x1b%-12345X"
    final tail = String.fromCharCodes(_pending);
    if (tail.contains('@PJL EOJ')) {
      _pending.clear();
      await _finishJob();
      _events.add(UsbStatusText('@PJL USTATUS DEVICE\r\nCODE=10001\r\nDISPLAY="Ready"\r\nONLINE=TRUE\r\n'));
    }
    return data.length;
  }

  @override
  Future<void> cancelWrite() async {
    _cancel = true;
  }

  @override
  Future<bool> ejectSmartInstall(String name) async => false;

  @override
  Future<(int, Uint8List, String)> readHttpResponse({int timeoutMs = 60000}) async =>
      throw StateError('No IPP channel on this device');

  @override
  Future<Map<String, dynamic>> scannerOpen(String name) async => throw StateError('No scanner');

  @override
  Future<void> scannerClose() async {}

  @override
  Future<int> scannerWrite(Uint8List data, {int timeoutMs = 2000}) async => throw StateError('No scanner');

  @override
  Future<Uint8List> scannerRead(int max, {int timeoutMs = 1000, bool interrupt = false}) async => Uint8List(0);
}
