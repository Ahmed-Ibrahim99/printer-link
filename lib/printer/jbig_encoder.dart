import 'dart:typed_data';

/// JBIG1 (ITU-T T.82) encoder for a single bi-level plane, lowest resolution
/// layer only (D = 0), as used by HP host-based "ZjStream" LaserJets.
///
/// The encoder reproduces the behaviour of JBIG-KIT (as bundled with foo2zjs)
/// for the option set used for the HP LaserJet Pro P1102 family:
///   order   = JBG_ILEAVE | JBG_SMID
///   options = JBG_DELAY_AT | JBG_LRLTWO | JBG_TPDON | JBG_TPBON | JBG_DPON
///   l0 = 128 lines per stripe, mx = 0 (no adaptive template), my = 0
/// i.e. a two-line template with typical prediction, every stripe ended by
/// ESC SDNORM.
///
/// Bitmap layout: rows of `(width + 7) >> 3` bytes, MSB first, 1 = black.
class JbigEncoder {
  JbigEncoder._();

  static const int orderIleaveSmid = 0x03;
  static const int optLrlTwo = 0x40;
  static const int optTpdOn = 0x10;
  static const int optTpbOn = 0x08;
  static const int optDpOn = 0x04;

  /// Options byte written into the BIH for the foo2zjs option set.
  static const int zjsOptions = optLrlTwo | optTpdOn | optTpbOn | optDpOn; // 0x5C

  static const int _tpb2cx = 0x195;
  static const int _markerEsc = 0xff;
  static const int _markerSdnorm = 0x02;

  /// Builds the 20 byte BIH (bi-level image header).
  static Uint8List header(int width, int height,
      {int l0 = 128, int order = orderIleaveSmid, int options = zjsOptions}) {
    final b = ByteData(20);
    b.setUint8(0, 0); // DL
    b.setUint8(1, 0); // D
    b.setUint8(2, 1); // P (planes)
    b.setUint8(3, 0); // reserved
    b.setUint32(4, width);
    b.setUint32(8, height);
    b.setUint32(12, l0);
    b.setUint8(16, 0); // MX
    b.setUint8(17, 0); // MY
    b.setUint8(18, order & 0x0f);
    b.setUint8(19, options & 0x7f);
    return b.buffer.asUint8List();
  }

  /// Encodes [bitmap] and returns the complete BIE (BIH followed by the
  /// stripe data). The caller's bitmap is not modified.
  static Uint8List encode(Uint8List bitmap, int width, int height,
      {int l0 = 128}) {
    final out = BytesBuilder(copy: false);
    out.add(header(width, height, l0: l0));
    out.add(encodeStripes(bitmap, width, height, l0: l0));
    return out.toBytes();
  }

  /// Encodes only the stripe data (BID) that follows the BIH.
  static Uint8List encodeStripes(Uint8List bitmap, int width, int height,
      {int l0 = 128}) {
    if (width <= 0 || height <= 0) {
      throw ArgumentError('Image must not be empty');
    }
    final hbpl = (width + 7) >> 3;
    if (bitmap.length < hbpl * height) {
      throw ArgumentError('Bitmap too small: ${bitmap.length} < ${hbpl * height}');
    }
    // JBIG-KIT clears the unused bits of the last byte of every row; work on
    // a copy when that is needed so the caller's buffer stays intact.
    Uint8List bmp = bitmap;
    if ((width & 7) != 0) {
      bmp = Uint8List.fromList(bitmap.sublist(0, hbpl * height));
      final mask = (0xff << (8 - (width & 7))) & 0xff;
      for (var y = 0; y < height; y++) {
        bmp[y * hbpl + hbpl - 1] &= mask;
      }
    }

    final result = _ByteSink(hbpl * height ~/ 8 + 1024);
    final enc = _ArithEncoder(result);
    final stripes = (height + l0 - 1) ~/ l0;
    var y = 0;
    var hp = 0; // index of the current line in bmp

    for (var stripe = 0; stripe < stripes; stripe++) {
      final reset = stripe == 0;
      enc.init(reuseStates: !reset);
      final sdeStart = result.length;

      // initialise typical prediction state
      int ltpOld;
      if (reset) {
        ltpOld = 0;
      } else {
        ltpOld = 1;
        var p1 = hp - hbpl;
        if (y > 1) {
          var q1 = p1 - hbpl;
          while (p1 < hp) {
            ltpOld = bmp[p1++] == bmp[q1++] ? 1 : 0;
            if (ltpOld == 0) break;
          }
        } else {
          while (p1 < hp) {
            ltpOld = bmp[p1++] == 0 ? 1 : 0;
            if (ltpOld == 0) break;
          }
        }
      }

      for (var i = 0; i < l0 && y < height; i++, y++) {
        // typical prediction (TPBON)
        var ltp = 1;
        var p1 = hp;
        if (i > 0 || !reset) {
          var q1 = hp - hbpl;
          while (q1 < hp) {
            ltp = bmp[p1++] == bmp[q1++] ? 1 : 0;
            if (ltp == 0) break;
          }
        } else {
          while (p1 < hp + hbpl) {
            ltp = bmp[p1++] == 0 ? 1 : 0;
            if (ltp == 0) break;
          }
        }
        enc.encode(_tpb2cx, ltp == ltpOld ? 1 : 0);
        ltpOld = ltp;
        if (ltp != 0) {
          hp += hbpl;
          continue;
        }

        // two line template, no adaptive pixel
        final haveAbove = i > 0 || !reset;
        var lineH1 = 0;
        var lineH2 = haveAbove ? bmp[hp - hbpl] << 8 : 0;
        final lastByteLimit = hbpl * 8 - 8;
        for (var j = 0; j < width; hp++) {
          lineH1 |= bmp[hp];
          if (j < lastByteLimit && haveAbove) {
            lineH2 |= bmp[hp - hbpl + 1];
          }
          do {
            lineH1 = (lineH1 << 1) & 0xffffffff;
            lineH2 = (lineH2 << 1) & 0xffffffff;
            enc.encode(((lineH2 >> 10) & 0x3f0) | ((lineH1 >> 9) & 0x00f),
                (lineH1 >> 8) & 1);
          } while ((++j & 7) != 0 && j < width);
        }
      }

      enc.flush();
      result.removeTrailingZeros(sdeStart);
      result.add(_markerEsc);
      result.add(_markerSdnorm);
    }
    return result.toBytes();
  }
}

/// Growable byte buffer with the operations the encoder needs.
class _ByteSink {
  _ByteSink(int initial) : _buf = Uint8List(initial < 64 ? 64 : initial);

  Uint8List _buf;
  int length = 0;

  void add(int b) {
    if (length == _buf.length) {
      final n = Uint8List(_buf.length * 2);
      n.setRange(0, length, _buf);
      _buf = n;
    }
    _buf[length++] = b;
  }

  /// Mirrors jbg_buf_remove_zeros(): strip trailing 0x00 bytes of the current
  /// SDE; if the last remaining byte is 0xFF re-append the stuffing 0x00.
  void removeTrailingZeros(int start) {
    while (length > start && _buf[length - 1] == 0) {
      length--;
    }
    if (length > start && _buf[length - 1] == 0xff) {
      add(0x00);
    }
  }

  Uint8List toBytes() => Uint8List.sublistView(_buf, 0, length);
}

/// QM arithmetic encoder (T.82 section 6.8 / JBIG-KIT jbig_ar.c).
class _ArithEncoder {
  _ArithEncoder(this._out);

  final _ByteSink _out;
  final Uint8List _st = Uint8List(4096);
  int _c = 0;
  int _a = 0x10000;
  int _sc = 0;
  int _ct = 11;
  int _buffer = -1;

  static const int _markerStuff = 0x00;
  static const int _markerEsc = 0xff;

  void init({required bool reuseStates}) {
    if (!reuseStates) _st.fillRange(0, _st.length, 0);
    _c = 0;
    _a = 0x10000;
    _sc = 0;
    _ct = 11;
    _buffer = -1;
  }

  void _byteOut(int b) => _out.add(b & 0xff);

  void encode(int cx, int pix) {
    final s = _st[cx];
    final ss = s & 0x7f;
    final lsz = _lsz[ss];

    if ((((pix << 7) ^ s) & 0x80) != 0) {
      // less probable symbol
      _a -= lsz;
      if (_a >= lsz) {
        _c += _a;
        _a = lsz;
      }
      _st[cx] = (s & 0x80) ^ _nlps[ss];
    } else {
      // more probable symbol
      _a -= lsz;
      if ((_a & 0xffff8000) != 0) return;
      if (_a < lsz) {
        _c += _a;
        _a = lsz;
      }
      _st[cx] = (s & 0x80) | _nmps[ss];
    }

    // renormalisation
    do {
      _a <<= 1;
      _c <<= 1;
      --_ct;
      if (_ct == 0) {
        final temp = _c >> 19;
        if ((temp & 0xffffff00) != 0) {
          // carry over all buffered 0xff bytes
          if (_buffer >= 0) {
            ++_buffer;
            _byteOut(_buffer);
            if (_buffer == _markerEsc) _byteOut(_markerStuff);
          }
          for (; _sc > 0; --_sc) {
            _byteOut(0x00);
          }
          _buffer = temp & 0xff;
        } else if (temp == 0xff) {
          ++_sc;
        } else {
          if (_buffer >= 0) _byteOut(_buffer);
          for (; _sc > 0; --_sc) {
            _byteOut(0xff);
            _byteOut(_markerStuff);
          }
          _buffer = temp;
        }
        _c &= 0x7ffff;
        _ct = 8;
      }
    } while (_a < 0x8000);
  }

  void flush() {
    final temp = (_a - 1 + _c) & 0xffff0000;
    if (temp < _c) {
      _c = temp + 0x8000;
    } else {
      _c = temp;
    }
    _c <<= _ct;
    if ((_c & 0xf8000000) != 0) {
      if (_buffer >= 0) {
        _byteOut(_buffer + 1);
        if (_buffer + 1 == _markerEsc) _byteOut(_markerStuff);
      }
      if ((_c & 0x7fff800) != 0) {
        for (; _sc > 0; --_sc) {
          _byteOut(0x00);
        }
      }
    } else {
      if (_buffer >= 0) _byteOut(_buffer);
      for (; _sc > 0; --_sc) {
        _byteOut(0xff);
        _byteOut(_markerStuff);
      }
    }
    if ((_c & 0x7fff800) != 0) {
      _byteOut((_c >> 19) & 0xff);
      if (((_c >> 19) & 0xff) == _markerEsc) _byteOut(_markerStuff);
      if ((_c & 0x7f800) != 0) {
        _byteOut((_c >> 11) & 0xff);
        if (((_c >> 11) & 0xff) == _markerEsc) _byteOut(_markerStuff);
      }
    }
  }

  static const List<int> _lsz = [
    0x5a1d, 0x2586, 0x1114, 0x080b, 0x03d8, 0x01da, 0x00e5, 0x006f, //
    0x0036, 0x001a, 0x000d, 0x0006, 0x0003, 0x0001, 0x5a7f, 0x3f25,
    0x2cf2, 0x207c, 0x17b9, 0x1182, 0x0cef, 0x09a1, 0x072f, 0x055c,
    0x0406, 0x0303, 0x0240, 0x01b1, 0x0144, 0x00f5, 0x00b7, 0x008a,
    0x0068, 0x004e, 0x003b, 0x002c, 0x5ae1, 0x484c, 0x3a0d, 0x2ef1,
    0x261f, 0x1f33, 0x19a8, 0x1518, 0x1177, 0x0e74, 0x0bfb, 0x09f8,
    0x0861, 0x0706, 0x05cd, 0x04de, 0x040f, 0x0363, 0x02d4, 0x025c,
    0x01f8, 0x01a4, 0x0160, 0x0125, 0x00f6, 0x00cb, 0x00ab, 0x008f,
    0x5b12, 0x4d04, 0x412c, 0x37d8, 0x2fe8, 0x293c, 0x2379, 0x1edf,
    0x1aa9, 0x174e, 0x1424, 0x119c, 0x0f6b, 0x0d51, 0x0bb6, 0x0a40,
    0x5832, 0x4d1c, 0x438e, 0x3bdd, 0x34ee, 0x2eae, 0x299a, 0x2516,
    0x5570, 0x4ca9, 0x44d9, 0x3e22, 0x3824, 0x32b4, 0x2e17, 0x56a8,
    0x4f46, 0x47e5, 0x41cf, 0x3c3d, 0x375e, 0x5231, 0x4c0f, 0x4639,
    0x415e, 0x5627, 0x50e7, 0x4b85, 0x5597, 0x504f, 0x5a10, 0x5522,
    0x59eb,
  ];

  static const List<int> _nmps = [
    1, 2, 3, 4, 5, 6, 7, 8, //
    9, 10, 11, 12, 13, 13, 15, 16,
    17, 18, 19, 20, 21, 22, 23, 24,
    25, 26, 27, 28, 29, 30, 31, 32,
    33, 34, 35, 9, 37, 38, 39, 40,
    41, 42, 43, 44, 45, 46, 47, 48,
    49, 50, 51, 52, 53, 54, 55, 56,
    57, 58, 59, 60, 61, 62, 63, 32,
    65, 66, 67, 68, 69, 70, 71, 72,
    73, 74, 75, 76, 77, 78, 79, 48,
    81, 82, 83, 84, 85, 86, 87, 71,
    89, 90, 91, 92, 93, 94, 86, 96,
    97, 98, 99, 100, 93, 102, 103, 104,
    99, 106, 107, 103, 109, 107, 111, 109,
    111,
  ];

  /// Low 7 bits: next state after LPS; bit 7: MPS/LPS switch.
  static const List<int> _nlps = [
    129, 14, 16, 18, 20, 23, 25, 28, //
    30, 33, 35, 9, 10, 12, 143, 36,
    38, 39, 40, 42, 43, 45, 46, 48,
    49, 51, 52, 54, 56, 57, 59, 60,
    62, 63, 32, 33, 165, 64, 65, 67,
    68, 69, 70, 72, 73, 74, 75, 77,
    78, 79, 48, 50, 50, 51, 52, 53,
    54, 55, 56, 57, 58, 59, 61, 61,
    193, 80, 81, 82, 83, 84, 86, 87,
    87, 72, 72, 74, 74, 75, 77, 77,
    208, 88, 89, 90, 91, 92, 93, 86,
    216, 95, 96, 97, 99, 99, 93, 223,
    101, 102, 103, 104, 99, 105, 106, 107,
    103, 233, 108, 109, 110, 111, 238, 112,
    240,
  ];
}
