import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'print_settings.dart';
import 'print_source.dart';

/// Places a source page on the selected paper and rasterises it.
class PageComposer {
  const PageComposer();

  /// Largest texture edge we ask the GPU for.
  static const int maxEdge = 4000;

  /// DPI used for the print raster before halftoning to 600 dpi.
  static double printDpi(PrintSettings s) {
    final longMm = math.max(s.paper.widthMm, s.paper.heightMm);
    return math.min(300.0, maxEdge / (longMm / 25.4));
  }

  /// Whether page [index] should be printed rotated (landscape content on a
  /// portrait sheet).
  static bool rotated(PrintSource src, int index, PrintSettings s) {
    switch (s.orientation) {
      case PageOrientation.portrait:
        return false;
      case PageOrientation.landscape:
        return true;
      case PageOrientation.auto:
        final c = src.contentSize(index);
        return c != null && c.width > c.height * 1.05;
    }
  }

  /// Renders page [index] at [dpi]. The returned image always has the
  /// paper's portrait dimensions; landscape layouts are rotated onto it.
  Future<ui.Image> render(PrintSource src, int index, PrintSettings s, double dpi) async {
    final pxPerMm = dpi / 25.4;
    final pw = (s.paper.widthMm * pxPerMm).round();
    final ph = (s.paper.heightMm * pxPerMm).round();
    final rot = rotated(src, index, s);

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, pw.toDouble(), ph.toDouble()));
    canvas.drawRect(Rect.fromLTWH(0, 0, pw.toDouble(), ph.toDouble()), Paint()..color = const Color(0xFFFFFFFF));

    // logical (possibly landscape) page
    final lw = rot ? ph.toDouble() : pw.toDouble();
    final lh = rot ? pw.toDouble() : ph.toDouble();
    if (rot) {
      canvas.translate(pw.toDouble(), 0);
      canvas.rotate(math.pi / 2);
    }
    final margin = s.marginMm * pxPerMm;
    final area = Rect.fromLTWH(margin, margin, lw - 2 * margin, lh - 2 * margin);

    final size = src.contentSize(index);
    Rect dst;
    if (size == null) {
      dst = area;
    } else {
      final fitted = applyBoxFit(s.fit == FitMode.fit ? BoxFit.contain : BoxFit.cover, size, area.size);
      dst = Alignment.center.inscribe(fitted.destination, area);
    }
    canvas.save();
    canvas.clipRect(area);
    await src.drawContent(index, canvas, dst, pxPerMm);
    canvas.restore();

    final picture = recorder.endRecording();
    final image = await picture.toImage(pw, ph);
    picture.dispose();
    return image;
  }
}
