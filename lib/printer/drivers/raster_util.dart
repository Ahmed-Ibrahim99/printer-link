import 'dart:math' as math;
import 'dart:typed_data';

/// A rendered page: RGBA pixels covering the whole sheet of paper at [dpi].
class PageRaster {
  PageRaster({required this.rgba, required this.width, required this.height, required this.dpi});

  final Uint8List rgba;
  final int width;
  final int height;
  final double dpi;
}

/// Samples a [PageRaster] at another resolution, one output line at a time,
/// so drivers never need a full-page buffer at printer resolution.
///
/// Output pixel (x, y) at [targetDpi] covers paper position
/// ((x + offsetX) / targetDpi, (y + offsetY) / targetDpi) inches.
class Resampler {
  Resampler(this.src, this.targetDpi, {this.offsetX = 0, this.offsetY = 0, required this.width}) {
    final scale = src.dpi / targetDpi;
    _x0 = Int32List(width);
    _fx = Int32List(width);
    for (var x = 0; x < width; x++) {
      final s = (x + offsetX + 0.5) * scale - 0.5;
      var i = s.floor();
      var f = ((s - i) * 256).round();
      if (i < 0) {
        i = 0;
        f = 0;
      }
      if (i >= src.width - 1) {
        i = src.width - 1;
        f = 0;
      }
      _x0[x] = i;
      _fx[x] = f;
    }
    _scaleY = scale;
  }

  final PageRaster src;
  final double targetDpi;
  final int offsetX;
  final int offsetY;
  final int width;
  late final Int32List _x0;
  late final Int32List _fx;
  late final double _scaleY;

  (int, int, int) _rows(int y) {
    final s = (y + offsetY + 0.5) * _scaleY - 0.5;
    var j = s.floor();
    var fy = ((s - j) * 256).round();
    if (j < 0) {
      j = 0;
      fy = 0;
    }
    if (j >= src.height - 1) {
      j = src.height - 1;
      fy = 0;
    }
    final j1 = j + 1 < src.height ? j + 1 : j;
    return (j, j1, fy);
  }

  /// Rec.601 luma of line [y] (0 = black, 255 = white), transparent = white.
  void grayLine(int y, Uint8List out) {
    final (j0, j1, fy) = _rows(y);
    final a = _row(0, j0, 1);
    final b = _row(1, j1, 1);
    final w = src.width;
    for (var x = 0; x < width; x++) {
      final i = _x0[x];
      final f = _fx[x];
      final i1 = i + 1 < w ? i + 1 : i;
      final top = a[i] * (256 - f) + a[i1] * f;
      final bot = b[i] * (256 - f) + b[i1] * f;
      out[x] = (top * (256 - fy) + bot * fy) >> 16;
    }
  }

  /// RGB of line [y] interleaved into [out] (3 bytes per pixel), over white.
  void rgbLine(int y, Uint8List out) {
    final (j0, j1, fy) = _rows(y);
    final a = _row(0, j0, 3);
    final b = _row(1, j1, 3);
    final w = src.width;
    final f0 = 256 - fy;
    for (var x = 0, o = 0; x < width; x++, o += 3) {
      final i = _x0[x] * 3;
      final f = _fx[x];
      final g = 256 - f;
      final i1 = _x0[x] + 1 < w ? i + 3 : i;
      out[o] = ((a[i] * g + a[i1] * f) * f0 + (b[i] * g + b[i1] * f) * fy) >> 16;
      out[o + 1] = ((a[i + 1] * g + a[i1 + 1] * f) * f0 + (b[i + 1] * g + b[i1 + 1] * f) * fy) >> 16;
      out[o + 2] = ((a[i + 2] * g + a[i1 + 2] * f) * f0 + (b[i + 2] * g + b[i1 + 2] * f) * fy) >> 16;
    }
  }

  // Two cached source rows, already composited over white (1 = luma, 3 = RGB).
  final _cacheRow = [-1, -1];
  final _cacheCh = [0, 0];
  final _cacheBuf = <Uint8List?>[null, null];

  /// Source row [j] with [ch] channels in cache [slot].
  Uint8List _row(int slot, int j, int ch) {
    if (_cacheRow[slot] == j && _cacheCh[slot] == ch) return _cacheBuf[slot]!;
    final other = 1 - slot;
    if (_cacheRow[other] == j && _cacheCh[other] == ch) {
      // swap so the row stays cached for the next line
      final r = _cacheRow[slot], c = _cacheCh[slot], buf = _cacheBuf[slot];
      _cacheRow[slot] = j;
      _cacheCh[slot] = ch;
      _cacheBuf[slot] = _cacheBuf[other];
      _cacheRow[other] = r;
      _cacheCh[other] = c;
      _cacheBuf[other] = buf;
      return _cacheBuf[slot]!;
    }
    final w = src.width;
    var buf = _cacheBuf[slot];
    if (buf == null || buf.length != w * ch) buf = _cacheBuf[slot] = Uint8List(w * ch);
    final p = src.rgba;
    final base = j * w * 4;
    if (ch == 1) {
      for (var x = 0, o = base; x < w; x++, o += 4) {
        final al = p[o + 3];
        var v = (p[o] * 77 + p[o + 1] * 150 + p[o + 2] * 29) >> 8;
        if (al != 255) v = (v * al + 255 * (255 - al)) ~/ 255;
        buf[x] = v;
      }
    } else {
      for (var x = 0, o = base, d = 0; x < w; x++, o += 4, d += 3) {
        final al = p[o + 3];
        if (al == 255) {
          buf[d] = p[o];
          buf[d + 1] = p[o + 1];
          buf[d + 2] = p[o + 2];
        } else {
          final white = 255 * (255 - al);
          buf[d] = (p[o] * al + white) ~/ 255;
          buf[d + 1] = (p[o + 1] * al + white) ~/ 255;
          buf[d + 2] = (p[o + 2] * al + white) ~/ 255;
        }
      }
    }
    _cacheRow[slot] = j;
    _cacheCh[slot] = ch;
    return buf;
  }
}

/// TIFF / PCL mode 2 / Canon PackBits run-length encoding.
Uint8List packBits(Uint8List data, [int start = 0, int? end]) {
  final e = end ?? data.length;
  final out = BytesBuilder(copy: false);
  final buf = Uint8List((e - start) + (e - start) ~/ 128 + 2);
  var o = 0;
  var i = start;
  while (i < e) {
    // run of identical bytes?
    var run = 1;
    while (i + run < e && run < 128 && data[i + run] == data[i]) {
      run++;
    }
    if (run >= 2) {
      buf[o++] = (257 - run) & 0xff; // -(run-1)
      buf[o++] = data[i];
      i += run;
      continue;
    }
    // literal: until a run of 2 starts or 128 bytes
    var lit = 1;
    while (i + lit < e && lit < 128) {
      if (i + lit + 1 < e && data[i + lit] == data[i + lit + 1]) break;
      lit++;
    }
    buf[o++] = lit - 1;
    for (var k = 0; k < lit; k++) {
      buf[o++] = data[i + k];
    }
    i += lit;
  }
  out.add(Uint8List.sublistView(buf, 0, o));
  return out.toBytes();
}

/// Inverse of [packBits] (used by tests).
Uint8List unpackBits(Uint8List data, int expected) {
  final out = Uint8List(expected);
  var o = 0;
  var i = 0;
  while (i < data.length && o < expected) {
    final n = data[i++];
    if (n < 128) {
      for (var k = 0; k <= n && i < data.length; k++) {
        out[o++] = data[i++];
      }
    } else if (n > 128) {
      final c = 257 - n;
      final v = data[i++];
      for (var k = 0; k < c && o < expected; k++) {
        out[o++] = v;
      }
    }
  }
  return out;
}

/// 8x8 Bayer threshold matrix (values 0..63).
const List<int> bayer8 = [
  0, 32, 8, 40, 2, 34, 10, 42, //
  48, 16, 56, 24, 50, 18, 58, 26,
  12, 44, 4, 36, 14, 46, 6, 38,
  60, 28, 52, 20, 62, 30, 54, 22,
  3, 35, 11, 43, 1, 33, 9, 41,
  51, 19, 59, 27, 49, 17, 57, 25,
  15, 47, 7, 39, 13, 45, 5, 37,
  63, 31, 55, 23, 61, 29, 53, 21,
];

/// Ordered-dither threshold in 0..255 (exclusive upper) for pixel (x, y),
/// shifted by [phase] so different ink channels do not line up.
int bayerThreshold(int x, int y, [int phase = 0]) =>
    (bayer8[(((y + phase * 3) & 7) << 3) | ((x + phase * 5) & 7)] * 4) + 2;

/// Simple tone curve lookup: darkness in [-1, 1] (positive = darker).
Uint8List toneLut(double darkness, {double gamma = 1.0}) {
  final lut = Uint8List(256);
  final d = darkness.clamp(-1.0, 1.0);
  for (var i = 0; i < 256; i++) {
    var v = i / 255.0;
    if (gamma != 1.0) v = _pow(v, gamma);
    v = d >= 0 ? _pow(v, 1 + d * 1.2) : _pow(v, 1 / (1 - d * 1.2));
    lut[i] = (v * 255 + 0.5).floor().clamp(0, 255);
  }
  lut[255] = 255;
  return lut;
}

double _pow(double x, double e) {
  if (x <= 0) return 0;
  if (x >= 1) return 1;
  return math.pow(x, e).toDouble();
}

/// Writes big-endian helpers into a growable builder.
class ByteWriter {
  final BytesBuilder _b = BytesBuilder(); // copies: callers reuse buffers
  final ByteData _tmp = ByteData(8);

  int get length => _b.length;
  void byte(int v) => _b.addByte(v & 0xff);
  void bytes(List<int> v) => _b.add(v);
  void ascii(String s) => _b.add(s.codeUnits);
  void u16be(int v) {
    _tmp.setUint16(0, v);
    _b.add(Uint8List.sublistView(_tmp, 0, 2));
  }

  void u16le(int v) {
    _tmp.setUint16(0, v, Endian.little);
    _b.add(Uint8List.sublistView(_tmp, 0, 2));
  }

  void u32be(int v) {
    _tmp.setUint32(0, v);
    _b.add(Uint8List.sublistView(_tmp, 0, 4));
  }

  void i32be(int v) {
    _tmp.setInt32(0, v);
    _b.add(Uint8List.sublistView(_tmp, 0, 4));
  }

  void f32be(double v) {
    _tmp.setFloat32(0, v);
    _b.add(Uint8List.sublistView(_tmp, 0, 4));
  }

  /// Fixed-size zero-padded string field.
  void fixedString(String s, int size) {
    final u = s.codeUnits;
    for (var i = 0; i < size; i++) {
      _b.addByte(i < u.length && i < size - 1 ? u[i] : 0);
    }
  }

  Uint8List take() => _b.takeBytes();
}
