import 'dart:typed_data';

import 'package:printlink/printer/mono_bitmap.dart';

/// Test-only JBIG1 decoder (single plane, D = 0, two- or three-line
/// template without AT moves, TPBON) written from the T.82 decoding
/// procedure. Used to prove the encoder output decodes to the input image.
MonoBitmap decodeBie(Uint8List bie) {
  final h = ByteData.sublistView(bie, 0, 20);
  if (h.getUint8(0) != 0 || h.getUint8(1) != 0 || h.getUint8(2) != 1) {
    throw const FormatException('only DL=0, D=0, P=1 supported');
  }
  final width = h.getUint32(4);
  final height = h.getUint32(8);
  final l0 = h.getUint32(12);
  final mx = h.getUint8(16);
  final options = h.getUint8(19);
  if (mx != 0) throw const FormatException('AT not supported in test decoder');
  final lrlTwo = (options & 0x40) != 0;
  final tpbOn = (options & 0x08) != 0;
  if ((options & 0x02) != 0) throw const FormatException('DPPRIV not supported');

  final img = MonoBitmap(width, height);
  var pos = 20;
  final dec = _ArithDecoder();
  final stripes = (height + l0 - 1) ~/ l0;
  var y = 0;

  int px(int x, int yy) => (x < 0 || x >= width || yy < 0) ? 0 : (img.get(x, yy) ? 1 : 0);

  for (var s = 0; s < stripes; s++) {
    // locate end-of-stripe marker (ESC followed by non-STUFF byte)
    var end = pos;
    while (true) {
      if (end + 1 >= bie.length) throw FormatException('missing SDE marker in stripe $s');
      if (bie[end] == 0xff && bie[end + 1] != 0x00) break;
      end += bie[end] == 0xff ? 2 : 1;
    }
    final marker = bie[end + 1];
    if (marker != 0x02 && marker != 0x03) {
      throw FormatException('unexpected marker 0x${marker.toRadixString(16)}');
    }
    final reset = s == 0 || marker == 0x03;
    dec.start(bie, pos, end, reuseStates: !reset);

    var ltpOld = 0; // reset: "previous line not typical"
    if (!reset) {
      // line y-1 typical w.r.t. y-2?
      ltpOld = 1;
      for (var x = 0; x < width; x++) {
        if (px(x, y - 1) != px(x, y - 2)) {
          ltpOld = 0;
          break;
        }
      }
    }

    for (var i = 0; i < l0 && y < height; i++, y++) {
      if (tpbOn) {
        final bit = dec.decode(lrlTwo ? 0x195 : 0x0e5);
        final ltp = bit == 1 ? ltpOld : 1 - ltpOld;
        ltpOld = ltp;
        if (ltp == 1) {
          if (y > 0) {
            final bpl = img.bytesPerRow;
            img.data.setRange(y * bpl, (y + 1) * bpl, img.data, (y - 1) * bpl);
          }
          continue;
        }
      }
      for (var x = 0; x < width; x++) {
        int cx;
        if (lrlTwo) {
          cx =
              (px(x - 3, y - 1) << 9) |
              (px(x - 2, y - 1) << 8) |
              (px(x - 1, y - 1) << 7) |
              (px(x, y - 1) << 6) |
              (px(x + 1, y - 1) << 5) |
              (px(x + 2, y - 1) << 4) |
              (px(x - 4, y) << 3) |
              (px(x - 3, y) << 2) |
              (px(x - 2, y) << 1) |
              px(x - 1, y);
        } else {
          cx =
              (px(x - 1, y - 2) << 9) |
              (px(x, y - 2) << 8) |
              (px(x + 1, y - 2) << 7) |
              (px(x - 2, y - 1) << 6) |
              (px(x - 1, y - 1) << 5) |
              (px(x, y - 1) << 4) |
              (px(x + 1, y - 1) << 3) |
              (px(x + 2, y - 1) << 2) |
              (px(x - 2, y) << 1) |
              px(x - 1, y);
        }
        if (dec.decode(cx) == 1) img.set(x, y, true);
      }
    }
    pos = end + 2;
  }
  if (pos != bie.length) {
    throw FormatException('${bie.length - pos} trailing bytes after last stripe');
  }
  return img;
}

class _ArithDecoder {
  final Uint8List st = Uint8List(4096);
  late Uint8List _d;
  int _p = 0;
  int _end = 0;
  int c = 0;
  int a = 0;
  int ct = 0;
  bool startup = true;

  void start(Uint8List d, int from, int end, {required bool reuseStates}) {
    if (!reuseStates) st.fillRange(0, st.length, 0);
    _d = d;
    _p = from;
    _end = end;
    c = 0;
    a = 1;
    ct = 0;
    startup = true;
  }

  int decode(int cx) {
    while (a < 0x8000 || startup) {
      while (ct <= 8 && ct >= 0) {
        if (_p >= _end) {
          ct = -1; // past the SDE: pad with zero bytes
          break;
        }
        if (_d[_p] == 0xff) {
          // only stuffed 0xFF can appear before _end
          c |= 0xff << (8 - ct);
          ct += 8;
          _p += 2;
        } else {
          c |= _d[_p++] << (8 - ct);
          ct += 8;
        }
      }
      c <<= 1;
      a <<= 1;
      if (ct >= 0) ct--;
      if (a == 0x10000) startup = false;
    }

    final s = st[cx];
    final ss = s & 0x7f;
    final lsz = _lsz[ss];
    int pix;
    a -= lsz;
    if ((c >> 16) < a) {
      if ((a & 0xffff8000) != 0) return s >> 7;
      if (a < lsz) {
        pix = 1 - (s >> 7);
        st[cx] = (s & 0x80) ^ _nlps[ss];
      } else {
        pix = s >> 7;
        st[cx] = (s & 0x80) | _nmps[ss];
      }
    } else {
      c -= a << 16;
      if (a < lsz) {
        a = lsz;
        pix = s >> 7;
        st[cx] = (s & 0x80) | _nmps[ss];
      } else {
        a = lsz;
        pix = 1 - (s >> 7);
        st[cx] = (s & 0x80) ^ _nlps[ss];
      }
    }
    return pix;
  }

  // ITU-T T.82 Table 24 (identical to the JPEG QM-coder table).
  static const _lsz = [
    0x5a1d, 0x2586, 0x1114, 0x080b, 0x03d8, 0x01da, 0x00e5, 0x006f, 0x0036, 0x001a, //
    0x000d, 0x0006, 0x0003, 0x0001, 0x5a7f, 0x3f25, 0x2cf2, 0x207c, 0x17b9, 0x1182,
    0x0cef, 0x09a1, 0x072f, 0x055c, 0x0406, 0x0303, 0x0240, 0x01b1, 0x0144, 0x00f5,
    0x00b7, 0x008a, 0x0068, 0x004e, 0x003b, 0x002c, 0x5ae1, 0x484c, 0x3a0d, 0x2ef1,
    0x261f, 0x1f33, 0x19a8, 0x1518, 0x1177, 0x0e74, 0x0bfb, 0x09f8, 0x0861, 0x0706,
    0x05cd, 0x04de, 0x040f, 0x0363, 0x02d4, 0x025c, 0x01f8, 0x01a4, 0x0160, 0x0125,
    0x00f6, 0x00cb, 0x00ab, 0x008f, 0x5b12, 0x4d04, 0x412c, 0x37d8, 0x2fe8, 0x293c,
    0x2379, 0x1edf, 0x1aa9, 0x174e, 0x1424, 0x119c, 0x0f6b, 0x0d51, 0x0bb6, 0x0a40,
    0x5832, 0x4d1c, 0x438e, 0x3bdd, 0x34ee, 0x2eae, 0x299a, 0x2516, 0x5570, 0x4ca9,
    0x44d9, 0x3e22, 0x3824, 0x32b4, 0x2e17, 0x56a8, 0x4f46, 0x47e5, 0x41cf, 0x3c3d,
    0x375e, 0x5231, 0x4c0f, 0x4639, 0x415e, 0x5627, 0x50e7, 0x4b85, 0x5597, 0x504f,
    0x5a10, 0x5522, 0x59eb,
  ];
  // T.82 Table 24 NMPS / NLPS+SWITCH columns.
  static const _nmps = [
    1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 13, 15, 16, 17, 18, 19, 20, //
    21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 9, 37, 38, 39, 40,
    41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60,
    61, 62, 63, 32, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78, 79, 48,
    81, 82, 83, 84, 85, 86, 87, 71, 89, 90, 91, 92, 93, 94, 86, 96, 97, 98, 99, 100,
    93, 102, 103, 104, 99, 106, 107, 103, 109, 107, 111, 109, 111,
  ];
  static const _nlps = [
    129, 14, 16, 18, 20, 23, 25, 28, 30, 33, 35, 9, 10, 12, 143, 36, 38, 39, 40, 42, //
    43, 45, 46, 48, 49, 51, 52, 54, 56, 57, 59, 60, 62, 63, 32, 33, 165, 64, 65, 67,
    68, 69, 70, 72, 73, 74, 75, 77, 78, 79, 48, 50, 50, 51, 52, 53, 54, 55, 56, 57,
    58, 59, 61, 61, 193, 80, 81, 82, 83, 84, 86, 87, 87, 72, 72, 74, 74, 75, 77, 77,
    208, 88, 89, 90, 91, 92, 93, 86, 216, 95, 96, 97, 99, 99, 93, 223, 101, 102, 103, 104,
    99, 105, 106, 107, 103, 233, 108, 109, 110, 111, 238, 112, 240,
  ];
}
