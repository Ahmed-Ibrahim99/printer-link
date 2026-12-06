import 'dart:typed_data';

import '../../print/page_encoder.dart' show rgbaToGray, stretchLevels;
import '../mono_bitmap.dart';
import '../zjs_writer.dart';
import 'driver.dart';
import 'raster_util.dart';

/// HP host-based LaserJets (ZjStream + JBIG): P1102, P1102w, P1106, P1108,
/// P1566, P1606dn. Verified on a real P1102.
class ZjsDriver extends PrinterDriver {
  const ZjsDriver();

  @override
  String get id => 'zjs';
  @override
  String get name => 'HP ZjStream';
  @override
  String get description => 'HP LaserJet Pro P1100 / P1560 / P1600 (host-based)';
  @override
  bool get supportsColor => false;

  ZjsWriter _writer(JobConfig c) => ZjsWriter(
        ZjsJobOptions(paper: c.paper, tonerSave: c.tonerSave, density: c.density),
        timestamp: c.timestamp,
      );

  @override
  Uint8List beginJob(JobConfig c) => (_writer(c)..beginDocument()).takeBytes();

  @override
  Uint8List encodePage(PageRaster page, JobConfig c, int pageIndex) {
    final gray = rgbaToGray(page.rgba, page.width, page.height);
    if (c.autoLevels) stretchLevels(gray);
    final mono = halftonePage(
      gray: gray,
      srcWidth: page.width,
      srcHeight: page.height,
      pageWidth: c.paper.widthDots600,
      pageHeight: c.paper.heightDots600,
      mode: c.halftone,
      darkness: c.darkness,
    );
    final w = _writer(c)..addPage(mono, realWidth: c.paper.widthDots600);
    return w.takeBytes();
  }

  @override
  Uint8List endJob(JobConfig c, int pageCount) => _writer(c).endDocument();
}
