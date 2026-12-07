import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:pdfx/pdfx.dart' as pdfx;

import '../printer/mono_bitmap.dart';
import 'print_settings.dart';

enum SourceKind { photo, pdf, note, scan, test }

/// Something that can be printed: a set of pages whose content is drawn into
/// a destination rectangle on the page.
abstract class PrintSource {
  String get title;
  SourceKind get kind;
  int get pageCount;
  HalftoneMode get defaultHalftone => kind == SourceKind.photo ? HalftoneMode.photo : HalftoneMode.document;

  /// Intrinsic size (any unit) of page [index]; only the aspect ratio is used.
  /// Vector sources that lay themselves out on the paper return null.
  Size? contentSize(int index);

  /// Draws page [index] scaled into [dst]. [pixelsPerMm] tells raster
  /// sources how much resolution is needed.
  Future<void> drawContent(int index, Canvas canvas, Rect dst, double pixelsPerMm);

  /// Called whenever print settings change (e.g. to paginate text).
  void prepare(PrintSettings settings) {}

  Future<void> dispose() async {}
}

// ------------------------------------------------------------------ images

class ImageFileSource extends PrintSource {
  ImageFileSource._(this.files, this._sizes, this.kind, this.title);

  /// Opens image files; each image becomes one page.
  static Future<ImageFileSource> open(List<File> files, {SourceKind kind = SourceKind.photo, String? title}) async {
    final sizes = <Size>[];
    for (final f in files) {
      sizes.add(await _orientedSize(await f.readAsBytes()));
    }
    final t = title ?? (files.length == 1 ? files.first.uri.pathSegments.last : '${files.length} photos');
    return ImageFileSource._(files, sizes, kind, t);
  }

  final List<File> files;
  final List<Size> _sizes;
  @override
  final SourceKind kind;
  @override
  final String title;

  @override
  int get pageCount => files.length;

  @override
  Size? contentSize(int index) => _sizes[index];

  static Future<Size> _orientedSize(Uint8List bytes) async {
    // Decoding a tiny version applies EXIF orientation, unlike ImageDescriptor.
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: 64);
    final frame = await codec.getNextFrame();
    final s = Size(frame.image.width.toDouble(), frame.image.height.toDouble());
    frame.image.dispose();
    codec.dispose();
    return s;
  }

  @override
  Future<void> drawContent(int index, Canvas canvas, Rect dst, double pixelsPerMm) async {
    final bytes = await files[index].readAsBytes();
    final s = _sizes[index];
    // decode no larger than needed for the destination
    final needW = dst.width.ceil();
    final codec = s.width >= s.height
        ? await ui.instantiateImageCodec(bytes, targetWidth: math.min(needW, 6000))
        : await ui.instantiateImageCodec(bytes, targetHeight: math.min(dst.height.ceil(), 6000));
    final frame = await codec.getNextFrame();
    final img = frame.image;
    paintImage(canvas: canvas, rect: dst, image: img, fit: BoxFit.fill, filterQuality: FilterQuality.medium);
    img.dispose();
    codec.dispose();
  }
}

// --------------------------------------------------------------------- PDF

class PdfSource extends PrintSource {
  PdfSource._(this._doc, this._sizes, this.title);

  static Future<PdfSource> open(String path, {String? title}) async {
    final doc = await pdfx.PdfDocument.openFile(path);
    final sizes = <Size>[];
    for (var i = 1; i <= doc.pagesCount; i++) {
      final p = await doc.getPage(i);
      sizes.add(Size(p.width, p.height));
      await p.close();
    }
    return PdfSource._(doc, sizes, title ?? File(path).uri.pathSegments.last);
  }

  final pdfx.PdfDocument _doc;
  final List<Size> _sizes;
  @override
  final String title;
  Future<void> _lock = Future.value();

  @override
  SourceKind get kind => SourceKind.pdf;

  @override
  int get pageCount => _sizes.length;

  @override
  Size? contentSize(int index) => _sizes[index];

  @override
  Future<void> drawContent(int index, Canvas canvas, Rect dst, double pixelsPerMm) {
    // Android's PdfRenderer allows only one open page at a time.
    final run = _lock.then((_) async {
      final page = await _doc.getPage(index + 1);
      try {
        final w = dst.width.clamp(16, 4000).toDouble();
        final h = (w * _sizes[index].height / _sizes[index].width).clamp(16, 5600).toDouble();
        final rendered = await page.render(
          width: w,
          height: h,
          format: pdfx.PdfPageImageFormat.png,
          backgroundColor: '#FFFFFF',
          forPrint: true,
        );
        if (rendered == null) throw StateError('Could not render PDF page ${index + 1}');
        final codec = await ui.instantiateImageCodec(rendered.bytes);
        final frame = await codec.getNextFrame();
        paintImage(
          canvas: canvas,
          rect: dst,
          image: frame.image,
          fit: BoxFit.fill,
          filterQuality: FilterQuality.medium,
        );
        frame.image.dispose();
        codec.dispose();
      } finally {
        await page.close();
      }
    });
    _lock = run.catchError((_) {});
    return run;
  }

  @override
  Future<void> dispose() => _doc.close();
}

// -------------------------------------------------------------------- text

class TextNoteSource extends PrintSource {
  TextNoteSource({
    required this.noteTitle,
    required this.body,
    this.large = false,
    this.boldTitle = true,
    this.fontFamily,
  });

  final String noteTitle;
  final String body;
  final bool large;
  final bool boldTitle;
  final String? fontFamily;

  /// Text is always laid out at this resolution (300 dpi) and scaled when
  /// drawn, so preview and print paginate identically.
  static const double layoutPxPerMm = 300 / 25.4;
  static const _ptToMm = 25.4 / 72.0;

  Size? _box; // layout box in layout pixels
  List<double> _pageStarts = const [0];
  double _titleBlock = 0;

  @override
  String get title => noteTitle.trim().isEmpty ? 'Quick note' : noteTitle.trim();

  @override
  SourceKind get kind => SourceKind.note;

  @override
  Size? contentSize(int index) => null;

  @override
  int get pageCount => _pageStarts.length;

  double get _bodyPt => large ? 16 : 11;
  double get _titlePt => large ? 26 : 20;

  TextStyle get _bodyStyle => TextStyle(
    fontSize: _bodyPt * _ptToMm * layoutPxPerMm,
    height: 1.4,
    color: const Color(0xFF000000),
    fontFamily: fontFamily,
  );

  TextStyle get _titleStyle => TextStyle(
    fontSize: _titlePt * _ptToMm * layoutPxPerMm,
    height: 1.25,
    fontWeight: boldTitle ? FontWeight.w800 : FontWeight.w500,
    color: const Color(0xFF000000),
    fontFamily: fontFamily,
  );

  TextPainter _titlePainter(double width) => TextPainter(
    text: TextSpan(text: title, style: _titleStyle),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: width);

  TextPainter _bodyPainter(double width) => TextPainter(
    text: TextSpan(text: body, style: _bodyStyle),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: width);

  @override
  void prepare(PrintSettings settings) {
    final m = settings.marginMm;
    var w = settings.paper.widthMm - 2 * m;
    var h = settings.paper.heightMm - 2 * m;
    if (settings.orientation == PageOrientation.landscape) {
      final t = w;
      w = h;
      h = t;
    }
    _layout(Size(w * layoutPxPerMm, h * layoutPxPerMm));
  }

  void _layout(Size box) {
    if (_box == box) return;
    _box = box;
    final tp = _titlePainter(box.width);
    _titleBlock = tp.height + 6 * layoutPxPerMm;
    tp.dispose();
    final bp = _bodyPainter(box.width);
    final starts = <double>[0];
    var avail = box.height - _titleBlock;
    var pageTop = 0.0;
    for (final line in bp.computeLineMetrics()) {
      final top = line.baseline - line.ascent;
      final bottom = line.baseline + line.descent;
      if (bottom - pageTop > avail) {
        pageTop = top;
        starts.add(pageTop);
        avail = box.height;
      }
    }
    bp.dispose();
    _pageStarts = starts;
  }

  @override
  Future<void> drawContent(int index, Canvas canvas, Rect dst, double pixelsPerMm) async {
    final scale = pixelsPerMm / layoutPxPerMm;
    final box = Size(dst.width / scale, dst.height / scale);
    _layout(box);
    canvas.save();
    canvas.translate(dst.left, dst.top);
    canvas.scale(scale);
    canvas.clipRect(Offset.zero & box);
    var y = 0.0;
    if (index == 0) {
      final tp = _titlePainter(box.width);
      tp.paint(canvas, Offset.zero);
      final ruleY = tp.height + 2.5 * layoutPxPerMm;
      canvas.drawRect(
        Rect.fromLTWH(0, ruleY, box.width, 0.35 * layoutPxPerMm),
        Paint()..color = const Color(0xFF000000),
      );
      y = _titleBlock;
      tp.dispose();
    }
    final i = index.clamp(0, _pageStarts.length - 1);
    final start = _pageStarts[i];
    final end = i + 1 < _pageStarts.length ? _pageStarts[i + 1] : double.infinity;
    final bp = _bodyPainter(box.width);
    canvas.clipRect(Rect.fromLTWH(0, y, box.width, end.isFinite ? end - start : box.height));
    bp.paint(canvas, Offset(0, y - start));
    bp.dispose();
    canvas.restore();
  }
}

// --------------------------------------------------------------- test page

class TestPageSource extends PrintSource {
  TestPageSource({required this.printerName, this.details = const {}});

  final String printerName;
  final Map<String, String> details;

  @override
  String get title => 'Test page';

  @override
  SourceKind get kind => SourceKind.test;

  @override
  int get pageCount => 1;

  @override
  Size? contentSize(int index) => null;

  @override
  Future<void> drawContent(int index, Canvas canvas, Rect dst, double pixelsPerMm) async {
    final s = pixelsPerMm;
    final black = Paint()..color = const Color(0xFF000000);
    final stroke = Paint()
      ..color = const Color(0xFF000000)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.4 * s;
    canvas.save();
    canvas.translate(dst.left, dst.top);
    final w = dst.width;
    final h = dst.height;
    canvas.drawRect(Rect.fromLTWH(0, 0, w, h), stroke);

    void text(String t, double x, double y, double pt, {FontWeight weight = FontWeight.w400, double? maxW}) {
      final tp = TextPainter(
        text: TextSpan(
          text: t,
          style: TextStyle(fontSize: pt * 25.4 / 72 * s, fontWeight: weight, color: const Color(0xFF000000)),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: maxW ?? (w - x - 10 * s));
      tp.paint(canvas, Offset(x, y));
      tp.dispose();
    }

    final m = 10 * s;
    text('PrintLink', m, m, 30, weight: FontWeight.w800);
    text('USB test page', m, m + 14 * s, 16, weight: FontWeight.w500);
    var y = m + 28 * s;
    text(printerName, m, y, 12, weight: FontWeight.w700);
    y += 7 * s;
    for (final e in details.entries) {
      text('${e.key}: ${e.value}', m, y, 10);
      y += 5.5 * s;
    }
    y += 6 * s;

    // grey ramp
    text('Grey levels', m, y, 10, weight: FontWeight.w700);
    y += 6 * s;
    const steps = 11;
    final rampW = (w - 2 * m) / steps;
    for (var i = 0; i < steps; i++) {
      final v = (255 * i / (steps - 1)).round();
      canvas.drawRect(Rect.fromLTWH(m + i * rampW, y, rampW, 14 * s), Paint()..color = Color.fromARGB(255, v, v, v));
    }
    canvas.drawRect(Rect.fromLTWH(m, y, rampW * steps, 14 * s), stroke);
    y += 22 * s;

    // line widths
    text('Line widths (0.1 - 1.0 mm)', m, y, 10, weight: FontWeight.w700);
    y += 7 * s;
    for (var i = 1; i <= 10; i++) {
      canvas.drawRect(Rect.fromLTWH(m, y, w - 2 * m, i * 0.1 * s), black);
      y += 4 * s;
    }
    y += 4 * s;

    // fine pattern / resolution wedges
    text('Resolution wedges', m, y, 10, weight: FontWeight.w700);
    y += 7 * s;
    final cx = w / 2;
    final cy = y + 32 * s;
    final r = 30 * s;
    for (var a = 0; a < 72; a++) {
      final t0 = a * 2 * math.pi / 72;
      final t1 = t0 + math.pi / 72;
      final path = Path()
        ..moveTo(cx, cy)
        ..lineTo(cx + r * math.cos(t0), cy + r * math.sin(t0))
        ..lineTo(cx + r * math.cos(t1), cy + r * math.sin(t1))
        ..close();
      canvas.drawPath(path, black);
    }
    y = cy + r + 10 * s;

    // text sizes
    for (final pt in [6.0, 8.0, 10.0, 12.0, 16.0]) {
      if (y > h - 20 * s) break;
      text('${pt.toStringAsFixed(0)} pt  The quick brown fox jumps over the lazy dog 0123456789', m, y, pt);
      y += (pt * 0.55 + 2.5) * s;
    }

    // corner marks to check the printable area
    for (final c in [Offset.zero, Offset(w, 0), Offset(0, h), Offset(w, h)]) {
      canvas.drawCircle(c, 3 * s, stroke);
    }
    text('If you can read this, USB printing works.', m, h - 12 * s, 11, weight: FontWeight.w600);
    canvas.restore();
  }
}
