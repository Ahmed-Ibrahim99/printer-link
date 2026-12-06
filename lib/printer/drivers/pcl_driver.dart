import 'dart:typed_data';

import '../../print/page_encoder.dart' show rgbaToGray, stretchLevels;
import '../mono_bitmap.dart';
import '../zjs_writer.dart';
import 'driver.dart';
import 'raster_util.dart';

/// PCL 5 raster graphics (monochrome, 600 dpi, TIFF/PackBits compression).
/// Understood by HP LaserJets with PCL, most Brother / Samsung / Kyocera /
/// Ricoh / Lexmark lasers with PCL emulation and many HP business inkjets.
class PclDriver extends PrinterDriver {
  const PclDriver();

  static const int dpi = 600;

  /// PCL's logical page starts 1/4 inch from the left paper edge (portrait).
  static const int logicalLeft = dpi ~/ 4;

  @override
  String get id => 'pcl';
  @override
  String get name => 'PCL 5';
  @override
  String get description => 'HP LaserJet (PCL), Brother, Samsung, Kyocera and other PCL lasers';
  @override
  bool get supportsColor => false;

  static int paperCode(PaperSize p) => switch (p) {
        PaperSize.letter => 2,
        PaperSize.legal => 3,
        PaperSize.a4 => 26,
        PaperSize.a5 => 25,
        PaperSize.executive => 1,
      };

  @override
  Uint8List beginJob(JobConfig c) {
    final w = ByteWriter();
    if (c.pjl) {
      w.ascii('\x1b%-12345X@PJL JOB NAME="${_clean(c.jobName)}"\r\n');
      w.ascii('@PJL SET ECONOMODE=${c.tonerSave ? 'ON' : 'OFF'}\r\n');
      w.ascii('@PJL ENTER LANGUAGE=PCL\r\n');
    }
    w.ascii('\x1bE'); // reset
    return w.take();
  }

  static String _clean(String s) => s.replaceAll(RegExp(r'[^\x20-\x7e]'), '_').replaceAll('"', "'");

  @override
  Uint8List encodePage(PageRaster page, JobConfig c, int pageIndex) {
    final pageW = c.paper.widthDots600;
    final pageH = c.paper.heightDots600;
    final gray = rgbaToGray(page.rgba, page.width, page.height);
    if (c.autoLevels) stretchLevels(gray);
    final mono = halftonePage(
      gray: gray,
      srcWidth: page.width,
      srcHeight: page.height,
      pageWidth: pageW,
      pageHeight: pageH,
      mode: c.halftone,
      darkness: c.darkness,
    );
    // Raster starts at the logical page origin: skip the first 1/4 inch.
    final rasterW = pageW - 2 * logicalLeft;
    final bpl = (rasterW + 7) >> 3;
    final w = ByteWriter();
    w.ascii('\x1b&l${paperCode(c.paper)}A'); // paper size
    w.ascii('\x1b&l0O'); // portrait
    w.ascii('\x1b&l0E'); // top margin 0
    w.ascii('\x1b&l1X'); // 1 copy
    w.ascii('\x1b*t${dpi}R'); // raster resolution
    w.ascii('\x1b*r${rasterW}S'); // raster width
    w.ascii('\x1b*r0F'); // follow logical page orientation
    w.ascii('\x1b*p0x0Y'); // cursor to top left of logical page
    w.ascii('\x1b*r1A'); // start raster at cursor
    w.ascii('\x1b*b2M'); // compression mode 2 (TIFF PackBits)
    final line = Uint8List(bpl);
    var blank = 0;
    for (var y = 0; y < pageH; y++) {
      // copy bits logicalLeft .. logicalLeft + rasterW of row y
      final rowStart = y * mono.bytesPerRow;
      const byteShift = logicalLeft >> 3; // logicalLeft is a multiple of 8
      line.setRange(0, bpl, mono.data, rowStart + byteShift);
      if (rasterW & 7 != 0) line[bpl - 1] &= (0xff << (8 - (rasterW & 7))) & 0xff;
      var empty = true;
      for (final b in line) {
        if (b != 0) {
          empty = false;
          break;
        }
      }
      if (empty) {
        blank++;
        continue;
      }
      if (blank > 0) {
        w.ascii('\x1b*b${blank}Y'); // skip blank rows
        blank = 0;
      }
      final packed = packBits(line);
      w.ascii('\x1b*b${packed.length}W');
      w.bytes(packed);
    }
    w.ascii('\x1b*rB'); // end raster
    w.byte(0x0c); // form feed
    return w.take();
  }

  @override
  Uint8List endJob(JobConfig c, int pageCount) {
    final w = ByteWriter();
    w.ascii('\x1bE');
    if (c.pjl) w.ascii('\x1b%-12345X@PJL EOJ\r\n\x1b%-12345X');
    return w.take();
  }
}
