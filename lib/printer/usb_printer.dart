import 'dart:async';

import 'package:flutter/services.dart';

/// A USB device as reported by the Android side.
class UsbDeviceInfo {
  UsbDeviceInfo({
    required this.name,
    required this.vendorId,
    required this.productId,
    this.manufacturer,
    this.product,
    this.serial,
    required this.hasPermission,
    required this.isPrinter,
    required this.hasMassStorage,
    this.hasIppUsb = false,
    this.hasScanner = false,
    this.hasRawPrinter = true,
  });

  factory UsbDeviceInfo.fromMap(Map<dynamic, dynamic> m) => UsbDeviceInfo(
        name: m['name'] as String,
        vendorId: (m['vendorId'] as num?)?.toInt() ?? 0,
        productId: (m['productId'] as num?)?.toInt() ?? 0,
        manufacturer: m['manufacturer'] as String?,
        product: m['product'] as String?,
        serial: m['serial'] as String?,
        hasPermission: m['hasPermission'] == true,
        isPrinter: m['isPrinter'] == true,
        hasMassStorage: m['hasMassStorage'] == true,
        hasIppUsb: m['hasIppUsb'] == true,
        hasScanner: m['hasScanner'] == true,
        hasRawPrinter: m['hasRawPrinter'] != false,
      );

  final String name;
  final int vendorId;
  final int productId;
  final String? manufacturer;
  final String? product;
  final String? serial;
  final bool hasPermission;
  final bool isPrinter;
  final bool hasMassStorage;

  /// Has an IPP-over-USB interface (USB printer class, protocol 4).
  final bool hasIppUsb;

  /// Has a vendor-specific bulk interface (MFP scanner, e.g. Canon PIXMA).
  final bool hasScanner;

  /// Has a classic (non-IPP) printer interface.
  final bool hasRawPrinter;

  bool get isCanon => vendorId == 0x04a9;

  bool get isHp => vendorId == 0x03f0;

  String get vidPid =>
      '${vendorId.toRadixString(16).padLeft(4, '0').toUpperCase()}:'
      '${productId.toRadixString(16).padLeft(4, '0').toUpperCase()}';

  String get label => product ?? (isHp ? 'HP USB device' : 'USB device $vidPid');
}

sealed class UsbEvent {}

class UsbAttached extends UsbEvent {
  UsbAttached(this.device);
  final UsbDeviceInfo device;
}

class UsbDetached extends UsbEvent {
  UsbDetached(this.name);
  final String name;
}

class UsbPermission extends UsbEvent {
  UsbPermission(this.name, this.granted);
  final String name;
  final bool granted;
}

class UsbStatusText extends UsbEvent {
  UsbStatusText(this.text);
  final String text;
}

class UsbWriteException implements Exception {
  UsbWriteException(this.code, this.message, this.written);
  final String code;
  final String message;
  final int written;
  @override
  String toString() => 'UsbWriteException($code, $message)';
}

/// Thin wrapper over the platform channels implemented in UsbPrinterPlugin.kt.
/// Abstract so the UI can be tested with a fake.
abstract class UsbPrinterApi {
  Stream<UsbEvent> get events;
  Future<List<UsbDeviceInfo>> listDevices();
  Future<bool> requestPermission(String name);
  Future<Map<String, dynamic>> open(String name, {String mode = 'raw'});

  /// Reads one HTTP response from the IPP-USB channel: (status, body, head).
  Future<(int, Uint8List, String)> readHttpResponse({int timeoutMs = 60000});

  Future<Map<String, dynamic>> scannerOpen(String name);
  Future<void> scannerClose();
  Future<int> scannerWrite(Uint8List data, {int timeoutMs = 2000});

  /// One bulk (or interrupt) IN read of up to [max] bytes; empty on timeout.
  Future<Uint8List> scannerRead(int max, {int timeoutMs = 1000, bool interrupt = false});
  Future<void> close();
  Future<String?> getDeviceId();
  Future<int?> getPortStatus();
  Future<bool> softReset();
  Future<int> write(Uint8List data, {int timeoutMs = 120000});
  Future<void> cancelWrite();
  Future<bool> ejectSmartInstall(String name);
}

class ChannelUsbPrinterApi implements UsbPrinterApi {
  static const _method = MethodChannel('printlink/usb');
  static const _events = EventChannel('printlink/usb_events');

  Stream<UsbEvent>? _stream;

  @override
  Stream<UsbEvent> get events => _stream ??= _events.receiveBroadcastStream().map((e) {
        final m = e as Map<dynamic, dynamic>;
        switch (m['type']) {
          case 'attached':
            return UsbAttached(UsbDeviceInfo.fromMap(m['device'] as Map));
          case 'detached':
            return UsbDetached(m['name'] as String);
          case 'permission':
            return UsbPermission(m['name'] as String, m['granted'] == true);
          default:
            return UsbStatusText((m['text'] ?? '') as String);
        }
      }).asBroadcastStream();

  @override
  Future<List<UsbDeviceInfo>> listDevices() async {
    final list = await _method.invokeListMethod<Map<dynamic, dynamic>>('listDevices') ?? const [];
    return list.map(UsbDeviceInfo.fromMap).toList();
  }

  @override
  Future<bool> requestPermission(String name) async =>
      await _method.invokeMethod<bool>('requestPermission', {'name': name}) ?? false;

  @override
  Future<Map<String, dynamic>> open(String name, {String mode = 'raw'}) async {
    final r = await _method.invokeMapMethod<String, dynamic>('open', {'name': name, 'mode': mode});
    return r ?? const {};
  }

  @override
  Future<(int, Uint8List, String)> readHttpResponse({int timeoutMs = 60000}) async {
    final r = await _method.invokeMapMethod<String, dynamic>('readHttpResponse', {'timeoutMs': timeoutMs});
    return (
      (r?['status'] as num?)?.toInt() ?? 0,
      (r?['body'] as Uint8List?) ?? Uint8List(0),
      (r?['head'] as String?) ?? '',
    );
  }

  @override
  Future<Map<String, dynamic>> scannerOpen(String name) async =>
      await _method.invokeMapMethod<String, dynamic>('scannerOpen', {'name': name}) ?? const {};

  @override
  Future<void> scannerClose() => _method.invokeMethod('scannerClose');

  @override
  Future<int> scannerWrite(Uint8List data, {int timeoutMs = 2000}) async {
    try {
      return await _method.invokeMethod<int>('scannerWrite', {'data': data, 'timeoutMs': timeoutMs}) ?? 0;
    } on PlatformException catch (e) {
      throw UsbWriteException(e.code, e.message ?? e.code, (e.details as num?)?.toInt() ?? 0);
    }
  }

  @override
  Future<Uint8List> scannerRead(int max, {int timeoutMs = 1000, bool interrupt = false}) async =>
      await _method.invokeMethod<Uint8List>(
          'scannerRead', {'max': max, 'timeoutMs': timeoutMs, 'interrupt': interrupt}) ??
      Uint8List(0);

  @override
  Future<void> close() => _method.invokeMethod('close');

  @override
  Future<String?> getDeviceId() => _method.invokeMethod<String>('getDeviceId');

  @override
  Future<int?> getPortStatus() => _method.invokeMethod<int>('getPortStatus');

  @override
  Future<bool> softReset() async => await _method.invokeMethod<bool>('softReset') ?? false;

  @override
  Future<int> write(Uint8List data, {int timeoutMs = 120000}) async {
    try {
      return await _method.invokeMethod<int>('write', {'data': data, 'timeoutMs': timeoutMs}) ?? 0;
    } on PlatformException catch (e) {
      throw UsbWriteException(e.code, e.message ?? e.code, (e.details as num?)?.toInt() ?? 0);
    }
  }

  @override
  Future<void> cancelWrite() => _method.invokeMethod('cancelWrite');

  @override
  Future<bool> ejectSmartInstall(String name) async =>
      await _method.invokeMethod<bool>('ejectSmartInstall', {'name': name}) ?? false;
}
