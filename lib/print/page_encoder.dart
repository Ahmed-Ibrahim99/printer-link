import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kDebugMode;

import '../printer/drivers/driver.dart';
import '../printer/drivers/raster_util.dart';

/// Everything needed to turn an RGBA page raster into printer bytes.
class EncodeRequest {
  EncodeRequest({
    required this.rgba,
    required this.width,
    required this.height,
    required this.dpi,
    required this.driverId,
    required this.config,
    required this.pageIndex,
  });

  final TransferableTypedData rgba;
  final int width;
  final int height;
  final double dpi;
  final String driverId;
  final JobConfig config;
  final int pageIndex;
}

class EncodedPage {
  EncodedPage(this.bytes);

  /// Printer bytes for one sheet (driver specific).
  final Uint8List bytes;
}

/// Runs [encodePageSync] on a background isolate.
///
/// Debug builds started from an IDE run with "pause isolates on start": every
/// new isolate waits until the debugger resumes it. Once the phone is
/// unplugged from the PC (to plug the printer in) no debugger is left, so a
/// background isolate would never start. Debug builds therefore encode on the
/// main isolate (slower UI while encoding, but no hang).
Future<EncodedPage> encodePage(EncodeRequest r) {
  if (kDebugMode) {
    return Future<void>.delayed(const Duration(milliseconds: 16)).then((_) => encodePageSync(r));
  }
  return Isolate.run(() => encodePageSync(r));
}

EncodedPage encodePageSync(EncodeRequest r) {
  final rgba = r.rgba.materialize().asUint8List();
  final page = PageRaster(rgba: rgba, width: r.width, height: r.height, dpi: r.dpi);
  return EncodedPage(driverById(r.driverId).encodePage(page, r.config, r.pageIndex));
}

/// Rec. 601 luma, composited over white.
Uint8List rgbaToGray(Uint8List rgba, int w, int h) {
  final n = w * h;
  final g = Uint8List(n);
  for (var i = 0, p = 0; i < n; i++, p += 4) {
    final a = rgba[p + 3];
    var y = (rgba[p] * 77 + rgba[p + 1] * 150 + rgba[p + 2] * 29) >> 8;
    if (a != 255) {
      y = (y * a + 255 * (255 - a)) ~/ 255;
    }
    g[i] = y;
  }
  return g;
}

/// Maps the 1st percentile to black and the "paper" level (85th percentile)
/// to white. Used for photographed documents.
void stretchLevels(Uint8List gray) {
  final hist = List<int>.filled(256, 0);
  for (final v in gray) {
    hist[v]++;
  }
  int percentile(double p) {
    final target = gray.length * p;
    var acc = 0;
    for (var i = 0; i < 256; i++) {
      acc += hist[i];
      if (acc >= target) return i;
    }
    return 255;
  }

  final lo = percentile(0.01);
  var hi = percentile(0.85);
  if (hi - lo < 40) return; // flat image, leave it
  hi = (hi - 8).clamp(lo + 30, 255);
  final lut = Uint8List(256);
  for (var i = 0; i < 256; i++) {
    lut[i] = (((i - lo) * 255) / (hi - lo)).round().clamp(0, 255);
  }
  for (var i = 0; i < gray.length; i++) {
    gray[i] = lut[gray[i]];
  }
}
