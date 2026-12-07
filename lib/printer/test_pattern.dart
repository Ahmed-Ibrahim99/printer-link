import 'dart:typed_data';

import 'mono_bitmap.dart';

/// Deterministic synthetic page used by tests and protocol verification.
/// It mixes blank areas, solid blocks, thin lines, ordered dither and
/// pseudo-random noise so every path of the JBIG coder gets exercised.
MonoBitmap syntheticPage(int width, int height, {int seed = 1}) {
  final bmp = MonoBitmap(width, height);
  var rnd = seed & 0x7fffffff;
  int next() {
    rnd = (rnd * 1103515245 + 12345) & 0x7fffffff;
    return rnd;
  }

  for (var y = 0; y < height; y++) {
    final band = (y * 8) ~/ height;
    for (var x = 0; x < width; x++) {
      bool black;
      switch (band) {
        case 0: // margins + solid "text" blocks
          black = (x ~/ 40) % 3 == 0 && (y ~/ 60) % 2 == 0 && x > 100 && x < width - 100;
        case 1: // diagonal lines
          black = ((x + y) % 97) < 3 || ((x - y) % 131).abs() < 2;
        case 2: // ordered grey ramp
          final level = (x * 17) ~/ width;
          const b = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5];
          black = b[(y & 3) * 4 + (x & 3)] < level;
        case 3: // blank
          black = false;
        case 4: // noise (dense)
          black = (next() >> 7) & 1 == 1;
        case 5: // sparse noise
          black = next() % 97 == 0;
        case 6: // checkerboard of varying cell size
          final c = 1 + (y ~/ 50) % 7;
          black = ((x ~/ c) + (y ~/ c)) & 1 == 1;
        default: // vertical stripes repeating identical rows (typical prediction)
          black = (x % 64) < 5;
      }
      if (black && x < width) bmp.set(x, y, true);
    }
  }
  return bmp;
}

/// Pads a bitmap on the right with white to [newWidth].
MonoBitmap padRight(MonoBitmap src, int newWidth) {
  final dst = MonoBitmap(newWidth, src.height);
  for (var y = 0; y < src.height; y++) {
    dst.data.setRange(
      y * dst.bytesPerRow,
      y * dst.bytesPerRow + src.bytesPerRow,
      Uint8List.sublistView(src.data, y * src.bytesPerRow, (y + 1) * src.bytesPerRow),
    );
    // clear bits past src.width inside the last copied byte
    if (src.width & 7 != 0) {
      final i = y * dst.bytesPerRow + src.bytesPerRow - 1;
      dst.data[i] &= (0xff << (8 - (src.width & 7))) & 0xff;
    }
  }
  return dst;
}
