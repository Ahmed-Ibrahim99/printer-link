import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../../print/page_encoder.dart' show stretchLevels;
import '../zjs_writer.dart';
import 'driver.dart';
import 'raster_util.dart';

/// Driverless printing: PWG Raster (PWG 5102.4) sent with IPP over USB
/// (IPP Everywhere / Mopria printers, most models since ~2015).
class PwgIppDriver extends PrinterDriver {
  const PwgIppDriver();

  static const int dpi = 300;

  @override
  String get id => 'ipp';
  @override
  String get name => 'Driverless (IPP)';
  @override
  String get description => 'Modern printers with IPP Everywhere, Mopria or AirPrint (USB or Wi-Fi)';
  @override
  bool get supportsColor => true;
  @override
  PrintTransport get transport => PrintTransport.ipp;

  static String pwgMediaName(PaperSize p) => switch (p) {
        PaperSize.a4 => 'iso_a4_210x297mm',
        PaperSize.letter => 'na_letter_8.5x11in',
        PaperSize.legal => 'na_legal_8.5x14in',
        PaperSize.a5 => 'iso_a5_148x210mm',
        PaperSize.executive => 'na_executive_7.25x10.5in',
      };

  @override
  Uint8List beginJob(JobConfig c) => switch (c.ippFormat) {
        'image/urf' => urfFileHeader(0),
        'image/jpeg' => Uint8List(0),
        _ => Uint8List.fromList('RaS2'.codeUnits), // PWG sync word
      };

  /// Apple raster file header; [pages] may be patched in once known.
  static Uint8List urfFileHeader(int pages) {
    final b = Uint8List(12);
    b.setRange(0, 7, 'UNIRAST'.codeUnits); // + NUL
    ByteData.sublistView(b).setUint32(8, pages);
    return b;
  }

  /// 32-byte Apple raster page header.
  static Uint8List urfPageHeader(int width, int height, int dpi, {required bool color, bool duplex = false}) {
    final b = Uint8List(32);
    final bd = ByteData.sublistView(b);
    b[0] = color ? 24 : 8; // bits per pixel
    b[1] = color ? 1 : 0; // sRGB / sGray
    b[2] = duplex ? 3 : 1; // duplex long edge / simplex
    b[3] = 4; // normal quality
    bd.setUint32(12, width);
    bd.setUint32(16, height);
    bd.setUint32(20, dpi);
    return b;
  }

  /// JPEG of the page for IPP printers without PWG raster support.
  static Uint8List encodeJpeg(PageRaster page, JobConfig c) {
    final dpi = c.ippDpi;
    final width = (c.paper.widthMm / 25.4 * dpi).round();
    final height = (c.paper.heightMm / 25.4 * dpi).round();
    final rs = Resampler(page, dpi.toDouble(), width: width);
    final lut = toneLut(c.darkness);
    final im = img.Image(width: width, height: height, numChannels: 3);
    final line = Uint8List(width * 3);
    for (var y = 0; y < height; y++) {
      rs.rgbLine(y, line);
      for (var x = 0; x < width; x++) {
        var r = lut[line[x * 3]], g = lut[line[x * 3 + 1]], b = lut[line[x * 3 + 2]];
        if (!c.color) r = g = b = (r * 77 + g * 150 + b * 29) >> 8;
        im.setPixelRgb(x, y, r, g, b);
      }
    }
    return img.encodeJpg(im, quality: 90);
  }

  @override
  Uint8List encodePage(PageRaster page, JobConfig c, int pageIndex) {
    if (c.ippFormat == 'image/jpeg') return encodeJpeg(page, c);
    final color = c.color;
    final dpi = c.ippDpi;
    final width = (c.paper.widthMm / 25.4 * dpi).round();
    final height = (c.paper.heightMm / 25.4 * dpi).round();
    final bpp = color ? 3 : 1;
    final rs = Resampler(page, dpi.toDouble(), width: width);
    final lut = toneLut(c.darkness);
    final w = ByteWriter();
    w.bytes(c.ippFormat == 'image/urf'
        ? urfPageHeader(width, height, dpi, color: color, duplex: c.duplex)
        : pageHeader(c, width, height, color: color, pageCount: 0));

    var prev = Uint8List(width * bpp);
    var cur = Uint8List(width * bpp);
    var repeat = -1; // number of extra repeats of prev
    void emit(Uint8List line, int rep) {
      w.byte(rep);
      encodeLine(line, bpp, w);
    }

    for (var y = 0; y < height; y++) {
      color ? rs.rgbLine(y, cur) : rs.grayLine(y, cur);
      for (var i = 0; i < cur.length; i++) {
        cur[i] = lut[cur[i]];
      }
      if (c.autoLevels && !color) stretchLevels(cur);
      if (repeat >= 0 && repeat < 255 && _equal(cur, prev)) {
        repeat++;
        continue;
      }
      if (repeat >= 0) emit(prev, repeat);
      final t = prev;
      prev = cur;
      cur = t;
      repeat = 0;
    }
    if (repeat >= 0) emit(prev, repeat);
    return w.take();
  }

  static bool _equal(Uint8List a, Uint8List b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// PWG raster line compression: runs of identical pixels and literal
  /// pixel groups, each up to 128 pixels.
  static void encodeLine(Uint8List line, int bpp, ByteWriter w) {
    final n = line.length ~/ bpp;
    bool same(int a, int b) {
      for (var k = 0; k < bpp; k++) {
        if (line[a * bpp + k] != line[b * bpp + k]) return false;
      }
      return true;
    }

    var i = 0;
    while (i < n) {
      var run = 1;
      while (i + run < n && run < 128 && same(i, i + run)) {
        run++;
      }
      if (run > 1 || i + 1 == n) {
        w.byte(run - 1); // repeat pixel run times
        w.bytes(Uint8List.sublistView(line, i * bpp, (i + 1) * bpp));
        i += run;
        continue;
      }
      var lit = 1;
      while (i + lit < n && lit < 128 && !(i + lit + 1 < n && same(i + lit, i + lit + 1))) {
        lit++;
      }
      if (lit == 1) {
        w.byte(0);
        w.bytes(Uint8List.sublistView(line, i * bpp, (i + 1) * bpp));
      } else {
        w.byte(257 - lit); // literal count
        w.bytes(Uint8List.sublistView(line, i * bpp, (i + lit) * bpp));
      }
      i += lit;
    }
  }

  /// The 1796 byte PWG raster page header (big-endian, CUPS v2 layout).
  static Uint8List pageHeader(JobConfig c, int width, int height, {required bool color, int pageCount = 0}) {
    final dpi = c.ippDpi;
    final b = ByteData(1796);
    final bytes = b.buffer.asUint8List();
    void str(int off, String s) => bytes.setRange(off, off + s.length, s.codeUnits);
    void u32(int off, int v) => b.setUint32(off, v);
    str(0, 'PwgRaster'); // MediaClass (required value)
    str(128, 'stationery'); // MediaType
    u32(276, dpi); // HWResolution x
    u32(280, dpi); // HWResolution y
    if (c.duplex) u32(272, 1); // Duplex
    u32(340, 1); // NumCopies
    u32(352, (c.paper.widthMm / 25.4 * 72).round()); // PageSize w (points)
    u32(356, (c.paper.heightMm / 25.4 * 72).round()); // PageSize h
    u32(372, width); // cupsWidth
    u32(376, height); // cupsHeight
    u32(384, 8); // cupsBitsPerColor
    u32(388, color ? 24 : 8); // cupsBitsPerPixel
    u32(392, width * (color ? 3 : 1)); // cupsBytesPerLine
    u32(396, 0); // cupsColorOrder: chunky
    u32(400, color ? 19 : 18); // cupsColorSpace: sRGB / sGray
    u32(420, color ? 3 : 1); // cupsNumColors
    u32(452, pageCount); // TotalPageCount (cupsInteger[0])
    u32(456, 1); // CrossFeedTransform (cupsInteger[1])
    u32(460, 1); // FeedTransform (cupsInteger[2])
    str(1732, pwgMediaName(c.paper)); // PageSizeName
    return bytes;
  }
  @override
  Uint8List endJob(JobConfig c, int pageCount) => Uint8List(0);
}
