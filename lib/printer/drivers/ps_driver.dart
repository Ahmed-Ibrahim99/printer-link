import 'dart:typed_data';

import '../../print/page_encoder.dart' show stretchLevels;
import 'driver.dart';
import 'raster_util.dart';

/// PostScript Level 2: one 300 dpi greyscale (or RGB) image per page,
/// RunLength + ASCII85 encoded. Works with any PostScript printer
/// (HP, Xerox, Lexmark, Kyocera, Brother BR-Script...).
class PostScriptDriver extends PrinterDriver {
  const PostScriptDriver();

  static const double dpi = 300;

  @override
  String get id => 'ps';
  @override
  String get name => 'PostScript';
  @override
  String get description => 'Any PostScript printer (PS, BR-Script, KPDL…)';
  @override
  bool get supportsColor => true;

  @override
  Uint8List beginJob(JobConfig c) {
    final w = ByteWriter();
    if (c.pjl) w.ascii('\x1b%-12345X@PJL JOB\r\n@PJL ENTER LANGUAGE=POSTSCRIPT\r\n');
    w.ascii(
      '%!PS-Adobe-3.0\n%%Creator: PrintLink\n%%Title: ${c.jobName.replaceAll(RegExp(r'[\r\n]'), ' ')}\n'
      '%%LanguageLevel: 2\n%%Pages: (atend)\n%%EndComments\n',
    );
    final pw = (c.paper.widthMm / 25.4 * 72).round();
    final ph = (c.paper.heightMm / 25.4 * 72).round();
    w.ascii('%%BeginSetup\n<< /PageSize [$pw $ph] >> setpagedevice\n%%EndSetup\n');
    return w.take();
  }

  @override
  Uint8List encodePage(PageRaster page, JobConfig c, int pageIndex) {
    final color = c.color;
    final pw = (c.paper.widthMm / 25.4 * 72).round();
    final ph = (c.paper.heightMm / 25.4 * 72).round();
    final width = (c.paper.widthMm / 25.4 * dpi).round();
    final height = (c.paper.heightMm / 25.4 * dpi).round();
    final rs = Resampler(page, dpi, width: width);
    final comps = color ? 3 : 1;
    final lut = toneLut(c.darkness);
    final raw = Uint8List(width * height * comps);
    final line = Uint8List(width * comps);
    for (var y = 0; y < height; y++) {
      color ? rs.rgbLine(y, line) : rs.grayLine(y, line);
      for (var i = 0; i < line.length; i++) {
        line[i] = lut[line[i]];
      }
      raw.setRange(y * line.length, (y + 1) * line.length, line);
    }
    if (c.autoLevels && !color) stretchLevels(raw);
    final w = ByteWriter();
    w.ascii('%%Page: ${pageIndex + 1} ${pageIndex + 1}\n');
    w.ascii('gsave\n$pw $ph scale\n');
    w.ascii(color ? '/DeviceRGB setcolorspace\n' : '/DeviceGray setcolorspace\n');
    w.ascii(
      '<< /ImageType 1 /Width $width /Height $height /BitsPerComponent 8\n'
      '   /Decode [${color ? '0 1 0 1 0 1' : '0 1'}] /ImageMatrix [$width 0 0 -$height 0 $height]\n'
      '   /DataSource currentfile /ASCII85Decode filter /RunLengthDecode filter >> image\n',
    );
    w.bytes(ascii85(runLengthEncode(raw)));
    w.ascii('~>\ngrestore\nshowpage\n');
    return w.take();
  }

  @override
  Uint8List endJob(JobConfig c, int pageCount) {
    final w = ByteWriter();
    w.ascii('%%Trailer\n%%Pages: $pageCount\n%%EOF\n');
    if (c.pjl) w.ascii('\x04\x1b%-12345X@PJL EOJ\r\n\x1b%-12345X');
    return w.take();
  }

  /// PostScript RunLengthEncode (like PackBits, with 128 as end of data).
  static Uint8List runLengthEncode(Uint8List data) {
    final packed = packBits(data);
    final out = Uint8List(packed.length + 1);
    out.setRange(0, packed.length, packed);
    out[packed.length] = 128;
    return out;
  }

  /// ASCII85 with line breaks every 64 characters (no `~>` terminator).
  static Uint8List ascii85(Uint8List data) {
    final out = BytesBuilder(copy: false);
    final buf = Uint8List(data.length ~/ 4 * 5 + 5 + data.length ~/ 51 + 2);
    var o = 0;
    var col = 0;
    void put(int ch) {
      buf[o++] = ch;
      if (++col == 64) {
        buf[o++] = 10;
        col = 0;
      }
    }

    var i = 0;
    for (; i + 4 <= data.length; i += 4) {
      final v = (data[i] << 24) | (data[i + 1] << 16) | (data[i + 2] << 8) | data[i + 3];
      if (v == 0) {
        put(0x7a); // 'z'
        continue;
      }
      var n = v;
      final d = List<int>.filled(5, 0);
      for (var k = 4; k >= 0; k--) {
        d[k] = n % 85;
        n ~/= 85;
      }
      for (final x in d) {
        put(x + 33);
      }
    }
    final rest = data.length - i;
    if (rest > 0) {
      var v = 0;
      for (var k = 0; k < 4; k++) {
        v = (v << 8) | (k < rest ? data[i + k] : 0);
      }
      final d = List<int>.filled(5, 0);
      var n = v;
      for (var k = 4; k >= 0; k--) {
        d[k] = n % 85;
        n ~/= 85;
      }
      for (var k = 0; k < rest + 1; k++) {
        put(d[k] + 33);
      }
    }
    out.add(Uint8List.sublistView(buf, 0, o));
    out.addByte(10);
    return out.toBytes();
  }
}
