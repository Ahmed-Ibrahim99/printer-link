import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// 1 bit per pixel bitmap, rows of [bytesPerRow] bytes, MSB first,
/// bit set = black (toner).
class MonoBitmap {
  MonoBitmap(this.width, this.height, [Uint8List? data])
      : bytesPerRow = (width + 7) >> 3,
        data = data ?? Uint8List(((width + 7) >> 3) * height) {
    if (this.data.length < bytesPerRow * height) {
      throw ArgumentError('data too small for ${width}x$height');
    }
  }

  final int width;
  final int height;
  final int bytesPerRow;
  final Uint8List data;

  bool get(int x, int y) =>
      (data[y * bytesPerRow + (x >> 3)] & (0x80 >> (x & 7))) != 0;

  void set(int x, int y, bool black) {
    final i = y * bytesPerRow + (x >> 3);
    final m = 0x80 >> (x & 7);
    data[i] = black ? (data[i] | m) : (data[i] & ~m);
  }

  int countBlack() {
    var n = 0;
    for (final b in data) {
      var v = b;
      while (v != 0) {
        v &= v - 1;
        n++;
      }
    }
    return n;
  }

  /// Binary PBM (P4) encoding, handy for debugging and tests.
  Uint8List toPbm() {
    final header = ascii.encode('P4\n$width $height\n');
    final out = Uint8List(header.length + bytesPerRow * height);
    out.setRange(0, header.length, header);
    out.setRange(header.length, out.length, data);
    return out;
  }
}

/// How grey levels are turned into toner dots.
enum HalftoneMode {
  /// Crisp text and line art; greys become a fine ordered pattern.
  document,

  /// Error diffusion tuned for photos on a mono laser.
  photo,
}

/// Converts an 8-bit greyscale image (0 = black, 255 = white) into a printer
/// page bitmap.
///
/// The source is stretched to exactly [pageWidth] x [pageHeight] dots; the
/// returned bitmap is padded on the right to a multiple of 128 dots (white),
/// as required by the ZjStream printers.
MonoBitmap halftonePage({
  required Uint8List gray,
  required int srcWidth,
  required int srcHeight,
  required int pageWidth,
  required int pageHeight,
  HalftoneMode mode = HalftoneMode.document,
  double darkness = 0.0,
}) {
  if (gray.length < srcWidth * srcHeight) {
    throw ArgumentError('gray buffer too small');
  }
  final paddedWidth = (pageWidth + 127) & ~127;
  final out = MonoBitmap(paddedWidth, pageHeight);
  final lut = _toneCurve(mode, darkness);

  if (mode == HalftoneMode.photo) {
    _photo(gray, srcWidth, srcHeight, out, pageWidth, lut);
  } else {
    _document(gray, srcWidth, srcHeight, out, pageWidth, lut);
  }
  return out;
}

/// Tone curve: compensates for dot gain of the laser engine and applies a
/// user darkness adjustment in [-1, 1].
Uint8List _toneCurve(HalftoneMode mode, double darkness) {
  final lut = Uint8List(256);
  final d = darkness.clamp(-1.0, 1.0);
  for (var i = 0; i < 256; i++) {
    var v = i / 255.0;
    if (mode == HalftoneMode.photo) {
      // lighten mid tones: printed dots spread and look darker than on screen
      v = _pow(v, 0.72);
    }
    // darkness > 0 -> darker
    v = d >= 0 ? _pow(v, 1.0 + d * 1.2) : _pow(v, 1.0 / (1.0 - d * 1.2));
    lut[i] = (v * 255.0 + 0.5).floor().clamp(0, 255);
  }
  lut[255] = 255; // paper stays white
  return lut;
}

double _pow(double x, double e) {
  if (x <= 0) return 0;
  if (x >= 1) return 1;
  return math.pow(x, e).toDouble();
}

// 4x4 Bayer matrix applied on 2x2 dot cells (an effective 300 lpi grid),
// which a laser engine reproduces far more reliably than single dots.
const List<int> _bayer4 = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5];

void _document(Uint8List gray, int sw, int sh, MonoBitmap out, int pageWidth,
    Uint8List lut) {
  final th = out.height;
  final bpl = out.bytesPerRow;
  final data = out.data;

  // thresholds 0..255 exclusive: black when value < threshold
  final thr = List<int>.generate(16, (i) => ((_bayer4[i] + 0.5) * 256 / 16).floor());

  // precompute horizontal sampling (bilinear, fixed point 8 bits)
  final x0 = Int32List(pageWidth);
  final fx = Int32List(pageWidth);
  final sx = sw / pageWidth;
  for (var x = 0; x < pageWidth; x++) {
    final s = (x + 0.5) * sx - 0.5;
    var i = s.floor();
    var f = ((s - i) * 256).round();
    if (i < 0) {
      i = 0;
      f = 0;
    }
    if (i >= sw - 1) {
      i = sw - 1;
      f = 0;
    }
    x0[x] = i;
    fx[x] = f;
  }
  final sy = sh / th;
  final row = Int32List(pageWidth);

  for (var y = 0; y < th; y++) {
    final s = (y + 0.5) * sy - 0.5;
    var j = s.floor();
    var fy = ((s - j) * 256).round();
    if (j < 0) {
      j = 0;
      fy = 0;
    }
    if (j >= sh - 1) {
      j = sh - 1;
      fy = 0;
    }
    final r0 = j * sw;
    final r1 = (j + 1 < sh ? j + 1 : j) * sw;
    final ifY = 256 - fy;
    for (var x = 0; x < pageWidth; x++) {
      final i = x0[x];
      final f = fx[x];
      final i1 = i + 1 < sw ? i + 1 : i;
      final top = gray[r0 + i] * (256 - f) + gray[r0 + i1] * f;
      final bot = gray[r1 + i] * (256 - f) + gray[r1 + i1] * f;
      row[x] = (top * ifY + bot * fy) >> 16;
    }
    final rowBase = y * bpl;
    final ty = ((y >> 1) & 3) << 2;
    for (var x = 0; x < pageWidth; x++) {
      final v = lut[row[x]];
      if (v < thr[ty + ((x >> 1) & 3)]) {
        data[rowBase + (x >> 3)] |= 0x80 >> (x & 7);
      }
    }
  }
}

void _photo(Uint8List gray, int sw, int sh, MonoBitmap out, int pageWidth,
    Uint8List lut) {
  // Error diffusion at a resolution of at most ~300 dpi (2x2 dot cells), then
  // replicate onto the 600 dpi grid.
  final th = out.height;
  final cw = (pageWidth + 1) >> 1;
  final ch = (th + 1) >> 1;
  final bpl = out.bytesPerRow;
  final data = out.data;

  // nearest/box resample source -> cell grid
  final cellX = Int32List(cw);
  for (var x = 0; x < cw; x++) {
    cellX[x] = ((x + 0.5) * sw / cw).floor().clamp(0, sw - 1);
  }
  var err = Int32List(cw + 2);
  var nextErr = Int32List(cw + 2);
  final cellRow = Uint8List(cw);

  for (var cy = 0; cy < ch; cy++) {
    final syIdx = ((cy + 0.5) * sh / ch).floor().clamp(0, sh - 1) * sw;
    nextErr.fillRange(0, nextErr.length, 0);
    final leftToRight = (cy & 1) == 0; // serpentine scan
    for (var k = 0; k < cw; k++) {
      final x = leftToRight ? k : cw - 1 - k;
      final v = lut[gray[syIdx + cellX[x]]] * 16 + err[x + 1];
      final black = v < 128 * 16;
      final e = black ? v : v - 255 * 16;
      cellRow[x] = black ? 1 : 0;
      // Floyd-Steinberg weights 7/16, 3/16, 5/16, 1/16 (values scaled by 16)
      if (leftToRight) {
        err[x + 2] += (e * 7) >> 4;
        nextErr[x] += (e * 3) >> 4;
        nextErr[x + 1] += (e * 5) >> 4;
        nextErr[x + 2] += e >> 4;
      } else {
        err[x] += (e * 7) >> 4;
        nextErr[x + 2] += (e * 3) >> 4;
        nextErr[x + 1] += (e * 5) >> 4;
        nextErr[x] += e >> 4;
      }
    }
    final tmp = err;
    err = nextErr;
    nextErr = tmp;

    for (var dy = 0; dy < 2; dy++) {
      final y = cy * 2 + dy;
      if (y >= th) break;
      final rowBase = y * bpl;
      for (var x = 0; x < pageWidth; x++) {
        if (cellRow[x >> 1] != 0) {
          data[rowBase + (x >> 3)] |= 0x80 >> (x & 7);
        }
      }
    }
  }
}
