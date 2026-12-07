import 'dart:typed_data';

import '../zjs_writer.dart';
import 'driver.dart';
import 'raster_util.dart';

/// Canon PIXMA "BJ raster" (Gutenprint's MP150 family protocol), used for the
/// PIXMA MP140 / MP150 / MP160 / MP180 / iP1800 generation of inkjets.
///
/// 600x600 dpi, multi-line raster blocks (ESC ( F) of 16 lines, PackBits
/// compressed. Colour mode: C and M with 3 levels (2 bits: none / small /
/// large drop), Y and K 1 bit. Black-only mode: K 1 bit.
class CanonBjDriver extends PrinterDriver {
  const CanonBjDriver();

  static const int dpi = 600;
  static const int linesPerBlock = 16;
  static const int modelId = 3; // MP150 family in Gutenprint
  static const int quality = 2; // "standard" plain-paper modes

  // Imageable area borders in points (Gutenprint MP150 caps).
  static const int borderLeft = 10, borderRight = 10, borderTop = 9, borderBottom = 15;

  @override
  String get id => 'canon_bj';
  @override
  String get name => 'Canon PIXMA (BJ raster)';
  @override
  String get description => 'Canon PIXMA MP140 / MP150 / MP160 / MP180, iP1800 inkjets';
  @override
  bool get supportsColor => true;

  static List<int> _esc28(int cmd, List<int> args) => [0x1b, 0x28, cmd, args.length & 0xff, args.length >> 8, ...args];

  /// Canon ESC ( P paper size codes.
  static int sizeCode(PaperSize p) => switch (p) {
    PaperSize.a4 => 0x03,
    PaperSize.letter => 0x0d,
    PaperSize.legal => 0x0f,
    PaperSize.a5 => 0x01,
    PaperSize.executive => 0x91,
  };

  static (int, int) _paperDots(PaperSize p) => switch (p) {
    PaperSize.a4 => (4961, 7016),
    PaperSize.letter => (5100, 6600),
    PaperSize.legal => (5100, 8400),
    PaperSize.a5 => (3497, 4961),
    PaperSize.executive => (4350, 6300),
  };

  /// Paper size in PostScript points (as Gutenprint's page size tables).
  static (int, int) paperPoints(PaperSize p) => switch (p) {
    PaperSize.a4 => (595, 842),
    PaperSize.letter => (612, 792),
    PaperSize.legal => (612, 1008),
    PaperSize.a5 => (420, 595),
    PaperSize.executive => (522, 756),
  };

  /// Printable width/height in points and dots.
  static ({int wPt, int hPt, int wDots, int hDots}) area(PaperSize p) {
    final (pw, ph) = paperPoints(p);
    final w = pw - borderLeft - borderRight;
    final h = ph - borderTop - borderBottom;
    return (wPt: w, hPt: h, wDots: w * dpi ~/ 72, hDots: h * dpi ~/ 72);
  }

  @override
  Uint8List beginJob(JobConfig c) {
    final w = ByteWriter();
    // Control mode block (Gutenprint control_cmd_PIXMA_iP2700)
    w.bytes([0x1b, 0x5b, 0x4b, 0x02, 0x00, 0x00, 0x1f]);
    w.ascii('BJLSTART\nControlMode=Common\nSetSilent=OFF\nBJLEND\n');
    // Reset
    w.bytes([0x1b, 0x5b, 0x4b, 0x02, 0x00, 0x00, 0x0f]);
    return w.take();
  }

  /// Page set-up commands, exactly in Gutenprint's canon_init_printer order.
  static Uint8List pageHeader(JobConfig c) {
    final color = c.color;
    final a = area(c.paper);
    final (paperW, paperH) = _paperDots(c.paper);
    final w = ByteWriter();
    w.bytes(_esc28(0x62, [0x01])); // ESC ( b: compression on
    w.bytes(_esc28(0x71, [0x01])); // ESC ( q: page id
    w.bytes(_esc28(0x64, [dpi >> 8, dpi & 0xff, dpi >> 8, dpi & 0xff])); // ESC ( d: y dpi, x dpi
    // ESC ( t: extended image format, 13 ink slots of (bits, 0, levels)
    final t = <int>[0x80, color ? 0x80 : 0x00, 0x01];
    final slots = List<List<int>>.generate(13, (_) => [0, 0, 0]);
    if (color) {
      slots[0] = [2, 0, 3]; // C: 2 bit, 3 levels
      slots[1] = [2, 0, 3]; // M
      slots[2] = [1, 0, 2]; // Y
      slots[3] = [1, 0, 2]; // K
    } else {
      slots[3] = [1, 0, 2]; // K only
    }
    for (final s in slots) {
      t.addAll(s);
    }
    w.bytes(_esc28(0x74, t));
    // ESC ( c: model id / mono flag, plain paper media code, quality
    w.bytes(_esc28(0x63, [(modelId << 4) | (color ? 0 : 1), 0x00, quality]));
    // ESC ( p: page margins (46 bytes)
    final p = ByteWriter();
    p.u16be((a.hPt + 1) * 5 ~/ 6);
    p.u16be(0);
    p.u16be((a.wPt + 1) * 5 ~/ 6);
    p.u16be(0);
    p.u32be(0);
    p.u16be(600);
    p.u32be(borderLeft * 600 ~/ 72); // area right (left offset)
    p.u32be(borderTop * 600 ~/ 72); // area top
    p.u32be(a.wPt * 600 ~/ 72); // area width
    p.u32be(a.hPt * 600 ~/ 72); // area length
    p.u32be(0);
    p.u32be(0);
    p.u32be(paperW);
    p.u32be(paperH);
    w.bytes(_esc28(0x70, p.take()));
    w.bytes(_esc28(0x50, [0x00, sizeCode(c.paper), 0x00, 0x00])); // ESC ( P: size, plain paper
    w.bytes(_esc28(0x54, [0x03, 0x04, 0x04])); // ESC ( T: both cartridges
    w.bytes(_esc28(0x6c, [(modelId << 4) | 0x04, 0x00])); // ESC ( l: auto sheet feeder, plain
    w.bytes(_esc28(0x49, [0x01])); // ESC ( I: multi-line raster on
    w.bytes(_esc28(0x4a, [linesPerBlock])); // ESC ( J: lines per block
    final channels = color ? 'CMYK' : 'K';
    w.bytes(_esc28(0x4c, channels.codeUnits)); // ESC ( L: channel order
    return w.take();
  }

  @override
  Uint8List encodePage(PageRaster page, JobConfig c, int pageIndex) {
    final color = c.color;
    final a = area(c.paper);
    final width = a.wDots;
    final height = a.hDots;
    final rs = Resampler(
      page,
      dpi.toDouble(),
      width: width,
      offsetX: borderLeft * dpi ~/ 72,
      offsetY: borderTop * dpi ~/ 72,
    );
    final lut = toneLut(c.darkness);

    final out = ByteWriter();
    out.bytes(pageHeader(c));

    final nCh = color ? 4 : 1;
    // per channel: bytes per line and the block buffer
    final bpl1 = (width + 7) >> 3; // 1 bit
    final bpl2 = (width * 2 + 7) >> 3; // 2 bit
    final lineBytes = color ? [bpl2, bpl2, bpl1, bpl1] : [bpl1];
    final lines = [for (var i = 0; i < nCh; i++) Uint8List(lineBytes[i])];
    final blocks = [for (var i = 0; i < nCh; i++) BytesBuilder(copy: true)];
    final rgb = Uint8List(width * 3);
    final gray = Uint8List(width);

    void flushBlocks() {
      for (var i = 0; i < nCh; i++) {
        final data = blocks[i].takeBytes();
        if (data.isEmpty) continue;
        out.bytes([0x1b, 0x28, 0x46, data.length & 0xff, data.length >> 8]); // ESC ( F
        out.bytes(data);
      }
    }

    // Dither thresholds repeat every 8 pixels: one 8-entry row per channel.
    final thr = [for (var i = 0; i < 4; i++) Int32List(8)];
    void thresholds(int y) {
      for (var p = 0; p < 4; p++) {
        final base = ((y + p * 3) & 7) << 3;
        final t = thr[p];
        for (var k = 0; k < 8; k++) {
          t[k] = bayer8[base | ((k + p * 5) & 7)] * 4 + 2;
        }
      }
    }

    for (var y = 0; y < height; y++) {
      for (final l in lines) {
        l.fillRange(0, l.length, 0);
      }
      thresholds(y);
      if (color) {
        rs.rgbLine(y, rgb);
        final lc = lines[0], lm = lines[1], ly = lines[2], lk = lines[3];
        final t0 = thr[0], t1 = thr[1], t2 = thr[2], t3 = thr[3];
        for (var x = 0, i = 0; x < width; x++, i += 3) {
          final r = lut[rgb[i]], g = lut[rgb[i + 1]], b = lut[rgb[i + 2]];
          // RGB -> CMYK with full black generation (grey uses black ink)
          var cc = 255 - r, mm = 255 - g, yy = 255 - b;
          var kk = cc < mm ? cc : mm;
          if (yy < kk) kk = yy;
          cc -= kk;
          mm -= kk;
          yy -= kk;
          final k8 = x & 7;
          // 2-bit C / M: 0 none, 1 small, 2 large drop
          final cs = cc * 2;
          var cl = cs >> 8;
          if ((cs & 0xff) > t0[k8]) cl++;
          if (cl > 2) cl = 2;
          final ms = mm * 2;
          var ml = ms >> 8;
          if ((ms & 0xff) > t1[k8]) ml++;
          if (ml > 2) ml = 2;
          final shift = 6 - ((x & 3) << 1);
          if (cl != 0) lc[x >> 2] |= cl << shift;
          if (ml != 0) lm[x >> 2] |= ml << shift;
          final bit = 0x80 >> k8;
          if (yy > t2[k8]) ly[x >> 3] |= bit;
          if (kk > t3[k8]) lk[x >> 3] |= bit;
        }
      } else {
        rs.grayLine(y, gray);
        final lk = lines[0];
        final t0 = thr[0];
        for (var x = 0; x < width; x++) {
          final k = 255 - lut[gray[x]];
          if (k > t0[x & 7]) lk[x >> 3] |= 0x80 >> (x & 7);
        }
      }
      for (var i = 0; i < nCh; i++) {
        final l = lines[i];
        var blank = true;
        for (final v in l) {
          if (v != 0) {
            blank = false;
            break;
          }
        }
        if (!blank) blocks[i].add(packBits(l));
        blocks[i].addByte(0x80); // end of line
      }
      if ((y + 1) % linesPerBlock == 0) flushBlocks();
    }
    // pad the last partial block with empty lines
    final missing = (linesPerBlock - height % linesPerBlock) % linesPerBlock;
    if (missing > 0) {
      for (var i = 0; i < nCh; i++) {
        for (var k = 0; k < missing; k++) {
          blocks[i].addByte(0x80);
        }
      }
      flushBlocks();
    }
    out.byte(0x0c); // form feed
    out.bytes(_esc28(0x62, [0x00])); // compression off
    return out.take();
  }

  @override
  Uint8List endJob(JobConfig c, int pageCount) => Uint8List.fromList([0x1b, 0x40]); // ESC @
}
