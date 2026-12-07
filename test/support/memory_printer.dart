import 'dart:async';
import 'dart:typed_data';

import 'package:printlink/printer/usb_printer.dart';

/// In-memory fake of the USB layer for tests.
class MemoryPrinterApi implements UsbPrinterApi {
  MemoryPrinterApi({this.devices = const [], this.deviceId, this.failAfterBytes});

  List<UsbDeviceInfo> devices;
  String? deviceId;
  int? failAfterBytes;
  bool permissionAnswer = true;
  final BytesBuilder received = BytesBuilder();
  // ignore: close_sinks
  final controller = StreamController<UsbEvent>.broadcast();
  int opens = 0;
  int resets = 0;
  bool cancelled = false;
  final List<String> permissionRequests = [];

  static UsbDeviceInfo p1102({bool permission = true}) => UsbDeviceInfo(
    name: '/dev/bus/usb/001/005',
    vendorId: 0x03f0,
    productId: 0x002a,
    manufacturer: 'Hewlett-Packard',
    product: 'HP LaserJet Professional P1102',
    hasPermission: permission,
    isPrinter: true,
    hasMassStorage: false,
  );

  static const p1102Id =
      'MFG:Hewlett-Packard;MDL:HP LaserJet Professional P1102;CMD:ZJS,PJL;CLS:PRINTER;FWVER:20100902;';

  @override
  Stream<UsbEvent> get events => controller.stream;

  @override
  Future<List<UsbDeviceInfo>> listDevices() async => devices;

  @override
  Future<bool> requestPermission(String name) async {
    permissionRequests.add(name);
    if (permissionAnswer) {
      devices = [
        for (final d in devices)
          d.name == name
              ? UsbDeviceInfo(
                  name: d.name,
                  vendorId: d.vendorId,
                  productId: d.productId,
                  manufacturer: d.manufacturer,
                  product: d.product,
                  hasPermission: true,
                  isPrinter: d.isPrinter,
                  hasMassStorage: d.hasMassStorage,
                )
              : d,
      ];
    }
    return permissionAnswer;
  }

  @override
  Future<Map<String, dynamic>> open(String name, {String mode = 'raw'}) async {
    opens++;
    return {'bidirectional': true, 'deviceId': deviceId};
  }

  @override
  Future<void> close() async {}

  @override
  Future<String?> getDeviceId() async => deviceId;

  @override
  Future<int?> getPortStatus() async => 0x18;

  @override
  Future<bool> softReset() async {
    resets++;
    return true;
  }

  @override
  Future<int> write(Uint8List data, {int timeoutMs = 120000}) async {
    await Future<void>.delayed(Duration.zero);
    final limit = failAfterBytes;
    if (limit != null && received.length + data.length > limit) {
      throw UsbWriteException('TIMEOUT', 'stalled', 0);
    }
    received.add(data);
    return data.length;
  }

  @override
  Future<void> cancelWrite() async {
    cancelled = true;
  }

  @override
  Future<bool> ejectSmartInstall(String name) async => true;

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
