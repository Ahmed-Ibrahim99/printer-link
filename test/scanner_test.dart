import 'dart:collection';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:printlink/printer/printer_controller.dart';
import 'package:printlink/printer/usb_printer.dart';
import 'package:printlink/scan/pixma_scanner.dart';

import 'support/memory_printer.dart';

/// Simulated Canon PIXMA MP140 scanner interface (generation 2), checking
/// every command the way the real firmware would (length field, checksum).
class FakePixma extends MemoryPrinterApi {
  FakePixma({this.calibrateAfter = 2, this.blockRows = 100})
    : super(
        devices: [
          UsbDeviceInfo(
            name: '/dev/bus/usb/001/007',
            vendorId: 0x04a9,
            productId: 0x172b,
            manufacturer: 'Canon',
            product: 'MP140 series',
            hasPermission: true,
            isPrinter: true,
            hasMassStorage: false,
            hasScanner: true,
          ),
        ],
        deviceId: 'MFG:Canon;CMD:BJL,BJRaster3,BSCCe;MDL:MP140 series;CLS:PRINTER;',
      );

  final int calibrateAfter;
  final int blockRows;
  final Queue<Uint8List> _replies = Queue();
  final List<int> commands = [];
  bool scannerIsOpen = false;
  int statusQueries = 0;
  bool sessionActive = false;
  // scan parameters
  int dpi = 0, wx = 0, h = 0, bpp = 0;
  int _rowsSent = 0;
  Uint8List? _pendingBlock;

  /// Deterministic image content: value depends on x, y and channel.
  static int pixel(int x, int y, int c) => (x * 3 + y * 7 + c * 50) & 0xff;

  Uint8List _ok([List<int> data = const []]) {
    final r = Uint8List(8 + data.length);
    r[0] = 0x06;
    r[1] = 0x06;
    r.setRange(8, r.length, data);
    return r;
  }

  @override
  Future<Map<String, dynamic>> scannerOpen(String name) async {
    scannerIsOpen = true;
    return {'interface': 1};
  }

  @override
  Future<void> scannerClose() async => scannerIsOpen = false;

  @override
  Future<int> scannerWrite(Uint8List data, {int timeoutMs = 2000}) async {
    expect(scannerIsOpen, isTrue);
    final bd = ByteData.sublistView(data);
    final code = bd.getUint16(0);
    commands.add(code);
    if (code == PixmaScanner.cmdReadImage) {
      expect(data.length, 16);
      expect(sessionActive, isTrue);
      final rowBytes = wx * bpp ~/ 8;
      final rows = (h - _rowsSent).clamp(0, blockRows);
      final img = Uint8List(rows * rowBytes);
      final ch = bpp ~/ 8;
      for (var r = 0; r < rows; r++) {
        for (var x = 0; x < wx; x++) {
          for (var c = 0; c < ch; c++) {
            img[r * rowBytes + x * ch + c] = pixel(x, _rowsSent + r, c);
          }
        }
      }
      _rowsSent += rows;
      final head = Uint8List(16);
      head[0] = 0x06;
      head[1] = 0x06;
      head[8] = _rowsSent >= h ? 0x28 : 0x00;
      ByteData.sublistView(head).setUint32(12, img.length);
      final full = Uint8List.fromList([...head, ...img]);
      // device sends the first 512 bytes, then the rest
      _replies.add(Uint8List.sublistView(full, 0, full.length < 512 ? full.length : 512));
      if (full.length > 512) _pendingBlock = Uint8List.sublistView(full, 512);
      return data.length;
    }
    final len = bd.getUint16(14);
    final payload = Uint8List.sublistView(data, 16);
    if (payload.isNotEmpty) {
      expect(payload.fold<int>(0, (a, b) => (a + b) & 0xff), 0, reason: 'checksum of 0x${code.toRadixString(16)}');
    }
    switch (code) {
      case PixmaScanner.cmdStatus:
        expect(len, 16);
        statusQueries++;
        final st = List<int>.filled(16, 0);
        st[9] = statusQueries > calibrateAfter ? 1 : 0;
        var sum = 0;
        for (var i = 0; i < 15; i++) {
          sum += st[i];
        }
        st[15] = (-sum) & 0xff;
        _replies.add(_ok(st));
      case PixmaScanner.cmdStartSession:
        expect(len, 0);
        sessionActive = true;
        _replies.add(_ok());
      case PixmaScanner.cmdSelectSource:
        expect(len, 12);
        expect(payload.sublist(0, 6), [1, 1, 0, 0, 0, 1]);
        _replies.add(_ok());
      case PixmaScanner.cmdGamma:
        expect(len, 2056);
        expect(payload[0], 0x10);
        expect(payload.sublist(2, 4), [0x08, 0x04]);
        _replies.add(_ok());
      case PixmaScanner.cmdScanParam:
        expect(len, 0x30);
        final p = ByteData.sublistView(payload);
        dpi = p.getUint16(4) & 0x7fff;
        expect(p.getUint16(6) & 0x7fff, dpi);
        expect(p.getUint16(4) & 0x8000, 0x8000);
        wx = p.getUint32(0x10);
        expect(wx % 32, 0);
        h = p.getUint32(0x14);
        bpp = payload[0x19];
        expect(payload[0x18], bpp == 24 ? 0x08 : 0x04);
        expect([payload[0x20], payload[0x23], payload[0x26], payload[0x27]], [0xff, 0x81, 0x02, 0x01]);
        _replies.add(_ok());
      case PixmaScanner.cmdAbortSession:
        sessionActive = false;
        _replies.add(_ok());
      default:
        fail('unexpected command 0x${code.toRadixString(16)}');
    }
    return data.length;
  }

  @override
  Future<Uint8List> scannerRead(int max, {int timeoutMs = 1000, bool interrupt = false}) async {
    if (interrupt) return Uint8List(0);
    if (_replies.isNotEmpty) return _replies.removeFirst();
    final p = _pendingBlock;
    if (p != null) {
      final n = p.length < max ? p.length : max;
      final out = Uint8List.fromList(p.sublist(0, n));
      _pendingBlock = n < p.length ? Uint8List.sublistView(p, n) : null;
      return out;
    }
    return Uint8List(0);
  }
}

void main() {
  Future<void> noSleep(Duration d) async {}

  test('colour scan at 150 dpi: full protocol and cropped RGB image', () async {
    final dev = FakePixma();
    final s = PixmaScanner(dev, dev.devices.first.name, sleep: noSleep);
    final stages = <String>[];
    final img = await s.scan(dpi: 150, color: true, widthIn: 2, heightIn: 1.5, onProgress: (f, st) => stages.add(st));
    expect(img.width, 300);
    expect(img.height, 225);
    expect(img.color, isTrue);
    expect(dev.dpi, 150);
    expect(dev.wx, 320); // 300 rounded up to 32
    expect(dev.bpp, 24);
    // order of commands
    expect(dev.commands.sublist(0, 5), [
      PixmaScanner.cmdStartSession,
      PixmaScanner.cmdSelectSource,
      PixmaScanner.cmdGamma,
      PixmaScanner.cmdScanParam,
      PixmaScanner.cmdStatus,
    ]);
    expect(dev.commands.last, PixmaScanner.cmdAbortSession);
    expect(dev.sessionActive, isFalse);
    expect(dev.scannerIsOpen, isFalse);
    // pixels cropped from the 320-wide raw lines
    for (final (x, y) in [(0, 0), (299, 0), (17, 100), (299, 224)]) {
      for (var c = 0; c < 3; c++) {
        expect(img.pixels[(y * 300 + x) * 3 + c], FakePixma.pixel(x, y, c), reason: '($x,$y,$c)');
      }
    }
    expect(stages, contains('Warming up the lamp'));
    expect(stages.last, 'Done');
  });

  test('greyscale scan uses 8 bits per pixel', () async {
    final dev = FakePixma(blockRows: 1000);
    final img = await PixmaScanner(dev, 'x', sleep: noSleep).scan(dpi: 300, color: false, widthIn: 1, heightIn: 1);
    expect(dev.bpp, 8);
    expect(img.width, 300);
    expect(img.height, 300);
    expect(img.pixels[5 * 300 + 7], FakePixma.pixel(7, 5, 0));
  });

  test('command checksum is the negated byte sum', () {
    final c = PixmaScanner.command(0xdd20, payload: [1, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0]);
    expect(c.length, 28);
    expect(ByteData.sublistView(c).getUint16(14), 12);
    expect(c.sublist(16).fold<int>(0, (a, b) => (a + b) & 0xff), 0);
  });

  test('controller: Canon MP140 gets the Canon driver and scanning', () async {
    final dev = FakePixma();
    final p = PrinterController(dev);
    await p.start();
    expect(p.isReady, isTrue);
    expect(p.driver.id, 'canon_bj');
    expect(p.canScan, isTrue);
    expect(p.supportsColor, isTrue);
    p.dispose();
  });

  test('controller: manual driver choice wins over detection', () async {
    final dev = FakePixma();
    final p = PrinterController(dev, driverOverride: (vp) => vp == '04A9:172B' ? 'pcl' : null);
    await p.start();
    expect(p.driver.id, 'pcl');
    expect(p.driverIsManual, isTrue);
    expect(p.detectedDriverId, 'canon_bj');
    p.dispose();
  });
}
