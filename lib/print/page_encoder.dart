import 'dart:isolate';
import 'dart:typed_data';

import '../printer/jbig_encoder.dart';
import '../printer/mono_bitmap.dart';

/// Everything needed to turn an RGBA page raster into a JBIG BIE.
class EncodeRequest {
  EncodeRequest({
    required this.rgba,
    required this.width,
    required this.height,
    required this.pageWidthDots,
    required this.pageHeightDots,
    required this.mode,
    required this.darkness,
    required this.autoLevels,
  });

  final TransferableTypedData rgba;
  final int width;
  final int height;
  final int pageWidthDots;
  final int pageHeightDots;
  final HalftoneMode mode;
  final double darkness;
  final bool autoLevels;
}

class EncodedPage {
  EncodedPage(this.bie, this.realWidth, this.blackDots);
  final Uint8List bie;
  final int realWidth;
  final int blackDots;
}

/// Runs [encodePageSync] on a background isolate.
Future<EncodedPage> encodePage(EncodeRequest r) => Isolate.run(() => encodePageSync(r));

EncodedPage encodePageSync(EncodeRequest r) {
  final rgba = r.rgba.materialize().asUint8List();
  final gray = rgbaToGray(rgba, r.width, r.height);
  if (r.autoLevels) stretchLevels(gray);
  final mono = halftonePage(
    gray: gray,
    srcWidth: r.width,
    srcHeight: r.height,
    pageWidth: r.pageWidthDots,
    pageHeight: r.pageHeightDots,
    mode: r.mode,
    darkness: r.darkness,
  );
  final bie = JbigEncoder.encode(mono.data, mono.width, mono.height);
  return EncodedPage(bie, r.pageWidthDots, mono.countBlack());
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
