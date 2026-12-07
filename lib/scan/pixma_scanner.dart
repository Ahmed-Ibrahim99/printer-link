import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import '../printer/usb_printer.dart';

/// Canon PIXMA scanner protocol, "generation 2" devices (PIXMA MP140, MP160,
/// MP180, MP210, MP220, MP460, MP470, MP500…), as documented by the SANE
/// pixma backend (pixma_mp150.c / pixma_common.c).
///
/// Commands: 16-byte header (be16 command, be16 length of data out + data
/// in at offset 14), optional payload whose last byte is a checksum (the
/// negated byte sum). Replies: 8-byte header with be16 status (0x0606 OK).
class PixmaScanner {
  PixmaScanner(this.api, this.deviceName, {this.sleep = _realSleep});

  final UsbPrinterApi api;
  final String deviceName;
  final Future<void> Function(Duration) sleep;

  static Future<void> _realSleep(Duration d) => Future<void>.delayed(d);

  static const int statusOk = 0x0606;
  static const int statusBusy = 0x1414;
  static const int statusFailed = 0x1515;

  static const int cmdStartSession = 0xdb20;
  static const int cmdSelectSource = 0xdd20;
  static const int cmdGamma = 0xee20;
  static const int cmdScanParam = 0xde20;
  static const int cmdStatus = 0xf320;
  static const int cmdAbortSession = 0xef20;
  static const int cmdReadImage = 0xd420;

  /// MP140 flatbed: 638 x 877 units of 1/75 inch (8.5 x 11.69 in).
  static const int maxWidth75 = 638;
  static const int maxHeight75 = 877;

  bool _cancel = false;
  Uint8List _status = Uint8List(16);

  void cancel() => _cancel = true;

  /// Builds a command; [payload] excludes the checksum byte, which is added.
  static Uint8List command(int code, {List<int>? payload, int dataIn = 0}) {
    final out = payload == null ? 0 : payload.length + 1;
    final b = Uint8List(16 + out);
    final bd = ByteData.sublistView(b);
    bd.setUint16(0, code);
    bd.setUint16(14, out + dataIn);
    if (payload != null) {
      b.setRange(16, 16 + payload.length, payload);
      var sum = 0;
      for (final v in payload) {
        sum += v;
      }
      b[16 + payload.length] = (-sum) & 0xff;
    }
    return b;
  }

  static int checksumOk(Uint8List data) => data.fold<int>(0, (a, b) => (a + b) & 0xff);

  Future<Uint8List> _transact(Uint8List cmd, int expectedLen, {int tries = 15}) async {
    await api.scannerWrite(cmd, timeoutMs: 2000);
    for (var t = 0; t < tries; t++) {
      final r = await api.scannerRead(math.max(expectedLen, 8), timeoutMs: 1000);
      if (r.isNotEmpty) return r;
      if (_cancel) throw const ScanCancelled();
    }
    throw const ScanException('The scanner did not answer');
  }

  int _stat(Uint8List r) => r.length >= 2 ? (r[0] << 8) | r[1] : 0;

  Future<Uint8List> _exec(int code, {List<int>? payload, int dataIn = 0, bool allowBusy = false}) async {
    final r = await _transact(command(code, payload: payload, dataIn: dataIn), 8 + dataIn);
    final s = _stat(r);
    if (s == statusBusy && allowBusy) return r;
    if (s != statusOk) {
      throw ScanException(
        s == statusBusy
            ? 'The scanner is busy'
            : s == statusFailed
            ? 'The scanner refused the command'
            : 'Unexpected scanner reply 0x${s.toRadixString(16)}',
      );
    }
    if (dataIn > 0 && r.length == 8 + dataIn && checksumOk(Uint8List.sublistView(r, 8)) != 0) {
      throw const ScanException('Scanner reply checksum error');
    }
    return r;
  }

  Future<void> _queryStatus() async {
    final r = await _exec(cmdStatus, dataIn: 16);
    if (r.length >= 24) _status = Uint8List.fromList(r.sublist(8, 24));
  }

  bool get isCalibrated => _status[9] == 1;
  bool get hasPaper => _status[1] == 0;

  Future<void> _drainInterrupt() async {
    for (var i = 0; i < 8; i++) {
      final r = await api.scannerRead(64, timeoutMs: 50, interrupt: true);
      if (r.isEmpty) break;
    }
  }

  /// 1024-entry 16-bit gamma table (little-endian), gamma 2.2 like SANE.
  static Uint8List gammaTable({double gamma = 2.2}) {
    final t = Uint8List(2048);
    final bd = ByteData.sublistView(t);
    for (var i = 0; i < 1024; i++) {
      final v = (math.pow(i / 1023, 1 / gamma) * 65535).round().clamp(0, 65535);
      bd.setUint16(i * 2, v, Endian.little);
    }
    return t;
  }

  /// scan_param payload (48 bytes without checksum = 47 + checksum).
  static List<int> scanParamPayload({
    required int dpi,
    required int x,
    required int y,
    required int w,
    required int h,
    required bool color,
  }) {
    final p = Uint8List(0x2f);
    final bd = ByteData.sublistView(p);
    final xs = x % 32;
    final wx = ((w + xs + 31) ~/ 32) * 32;
    bd.setUint16(0x04, dpi | 0x8000);
    bd.setUint16(0x06, dpi | 0x8000);
    bd.setUint32(0x08, x - xs);
    bd.setUint32(0x0c, y);
    bd.setUint32(0x10, wx);
    bd.setUint32(0x14, h);
    p[0x18] = color ? 0x08 : 0x04;
    p[0x19] = color ? 24 : 8;
    p[0x1a] = 0;
    p[0x20] = 0xff;
    p[0x23] = 0x81;
    p[0x26] = 0x02;
    p[0x27] = 0x01;
    return p;
  }

  static int rawWidth(int w, int x) {
    final xs = x % 32;
    return ((w + xs + 31) ~/ 32) * 32;
  }

  /// Scans the flatbed. [widthIn]/[heightIn] in inches from the top-left
  /// corner. Returns tightly packed RGB (3 bytes/pixel) or grey pixels.
  Future<ScanImage> scan({
    int dpi = 300,
    bool color = true,
    double widthIn = 8.5,
    double heightIn = 11.69,
    void Function(double fraction, String stage)? onProgress,
  }) async {
    _cancel = false;
    final w = math.min((widthIn * dpi).round(), maxWidth75 * dpi ~/ 75);
    final h = math.min((heightIn * dpi).round(), maxHeight75 * dpi ~/ 75);
    final channels = color ? 3 : 1;
    final wx = rawWidth(w, 0);
    onProgress?.call(0, 'Connecting to scanner');
    await api.scannerOpen(deviceName);
    var sessionOpen = false;
    try {
      await _drainInterrupt();
      // start session (retry while busy)
      var tries = 0;
      while (true) {
        final r = await _exec(cmdStartSession, allowBusy: true);
        if (_stat(r) == statusOk) break;
        if (++tries >= 10) throw const ScanException('The scanner stays busy. Wait until printing finishes.');
        await sleep(const Duration(seconds: 1));
      }
      sessionOpen = true;
      onProgress?.call(0.02, 'Preparing');
      final src = List<int>.filled(11, 0);
      src[0] = 1; // flatbed
      src[1] = 1;
      src[5] = 1; // generation 2
      await _exec(cmdSelectSource, payload: src);
      final gamma = Uint8List(2055);
      gamma[0] = 0x10;
      gamma[2] = 0x08;
      gamma[3] = 0x04;
      gamma.setRange(4, 4 + 2048, gammaTable());
      await _exec(cmdGamma, payload: gamma);
      await _exec(
        cmdScanParam,
        payload: scanParamPayload(dpi: dpi, x: 0, y: 0, w: w, h: h, color: color),
      );

      // wait for warm-up / calibration
      onProgress?.call(0.04, 'Warming up the lamp');
      await _queryStatus();
      var waited = 0;
      while (!isCalibrated) {
        if (_cancel) throw const ScanCancelled();
        if (++waited > 120) throw const ScanException('The scanner did not get ready (calibration timeout)');
        final ev = await api.scannerRead(64, timeoutMs: 1000, interrupt: true);
        if ((ev.length > 9 && (ev[9] & 2) != 0) || waited % 3 == 0) await _queryStatus();
      }
      await sleep(const Duration(seconds: 1));

      // read image blocks
      final expected = wx * h * channels;
      final raw = BytesBuilder(copy: false);
      var lastBlock = 0;
      while ((lastBlock & 0x28) != 0x28) {
        if (_cancel) throw const ScanCancelled();
        final req = Uint8List(16);
        final bd = ByteData.sublistView(req);
        bd.setUint16(0, cmdReadImage);
        bd.setUint32(12, (lastBlock & 0x20) == 0 ? 0x00080008 : 0x00000028);
        await api.scannerWrite(req, timeoutMs: 2000);
        var first = Uint8List(0);
        for (var t = 0; t < 30 && first.isEmpty; t++) {
          first = await api.scannerRead(512, timeoutMs: 1000);
          if (_cancel) throw const ScanCancelled();
        }
        if (first.length < 16) throw const ScanException('Scanner stopped sending the image');
        final s = _stat(first);
        if (s != statusOk) throw ScanException('Scanner reply 0x${s.toRadixString(16)} while reading');
        lastBlock = first[8] & 0x38;
        final len = ByteData.sublistView(first).getUint32(12);
        final block = BytesBuilder(copy: false)..add(Uint8List.sublistView(first, 16));
        var tries2 = 0;
        while (block.length < len) {
          final more = await api.scannerRead(math.min(len - block.length, 512 * 1024), timeoutMs: 3000);
          if (more.isEmpty) {
            if (++tries2 > 10) throw const ScanException('Image data stopped arriving');
            continue;
          }
          tries2 = 0;
          block.add(more);
        }
        final data = block.takeBytes();
        raw.add(data.length > len ? Uint8List.sublistView(data, 0, len) : data);
        if (len == 0) await sleep(const Duration(milliseconds: 10));
        onProgress?.call(0.05 + 0.95 * math.min(1.0, raw.length / expected), 'Scanning');
      }

      // crop raw lines (wx wide) to w
      final all = raw.takeBytes();
      final lineIn = wx * channels;
      final lines = all.length ~/ lineIn;
      final outH = math.min(lines, h);
      final out = Uint8List(w * channels * outH);
      for (var y = 0; y < outH; y++) {
        out.setRange(y * w * channels, (y + 1) * w * channels, all, y * lineIn);
      }
      onProgress?.call(1, 'Done');
      return ScanImage(out, w, outH, color, dpi);
    } finally {
      if (sessionOpen) {
        try {
          // drain anything left, then end the session
          for (var i = 0; i < 4; i++) {
            final r = await api.scannerRead(512 * 1024, timeoutMs: 200);
            if (r.isEmpty) break;
          }
          await _exec(cmdAbortSession);
        } catch (_) {}
      }
      try {
        await api.scannerClose();
      } catch (_) {}
    }
  }
}

class ScanImage {
  ScanImage(this.pixels, this.width, this.height, this.color, this.dpi);
  final Uint8List pixels;
  final int width;
  final int height;
  final bool color;
  final int dpi;
}

class ScanException implements Exception {
  const ScanException(this.message);
  final String message;
  @override
  String toString() => message;
}

class ScanCancelled implements Exception {
  const ScanCancelled();
}
