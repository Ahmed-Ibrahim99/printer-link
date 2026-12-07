import '../printer/mono_bitmap.dart';
import '../printer/zjs_writer.dart';

enum FitMode { fit, fill }

enum PageOrientation { auto, portrait, landscape }

class PrintSettings {
  const PrintSettings({
    this.paper = PaperSize.a4,
    this.copies = 1,
    this.fit = FitMode.fit,
    this.orientation = PageOrientation.auto,
    this.tonerSave = false,
    this.density = 3,
    this.halftone = HalftoneMode.document,
    this.autoLevels = false,
    this.pages,
    this.color = true,
    this.duplex = false,
  });

  final PaperSize paper;
  final int copies;
  final FitMode fit;
  final PageOrientation orientation;
  final bool tonerSave;

  /// 1 (lightest) .. 5 (darkest); 3 is the printer default.
  final int density;
  final HalftoneMode halftone;

  /// Stretch levels so a photographed page prints with a white background.
  final bool autoLevels;

  /// Zero based page indices to print, or null for all pages.
  final List<int>? pages;

  /// Print in colour when the printer supports it.
  final bool color;

  /// Print on both sides (only when the printer supports it).
  final bool duplex;

  /// Additional software darkening derived from [density] (-0.5 .. 0.5).
  double get darkness => (density - 3) * 0.25;

  /// Unprintable border of the P1102 is about 4 mm; keep content inside 5 mm.
  double get marginMm => fit == FitMode.fit ? 6.0 : 4.2;

  PrintSettings copyWith({
    PaperSize? paper,
    int? copies,
    FitMode? fit,
    PageOrientation? orientation,
    bool? tonerSave,
    int? density,
    HalftoneMode? halftone,
    bool? autoLevels,
    List<int>? pages,
    bool clearPages = false,
    bool? color,
    bool? duplex,
  }) =>
      PrintSettings(
        paper: paper ?? this.paper,
        copies: copies ?? this.copies,
        fit: fit ?? this.fit,
        orientation: orientation ?? this.orientation,
        tonerSave: tonerSave ?? this.tonerSave,
        density: density ?? this.density,
        halftone: halftone ?? this.halftone,
        autoLevels: autoLevels ?? this.autoLevels,
        pages: clearPages ? null : (pages ?? this.pages),
        color: color ?? this.color,
        duplex: duplex ?? this.duplex,
      );

  List<int> selectedPages(int pageCount) {
    final p = pages;
    if (p == null) return List.generate(pageCount, (i) => i);
    return p.where((i) => i >= 0 && i < pageCount).toList();
  }

  ZjsJobOptions toJobOptions() =>
      ZjsJobOptions(paper: paper, tonerSave: tonerSave, density: density);
}

/// Parses "1-3, 5, 8-9" (1 based) into zero based indices. Returns null for
/// an empty string (all pages) and throws [FormatException] for bad input.
List<int>? parsePageRange(String text, int pageCount) {
  final t = text.trim();
  if (t.isEmpty) return null;
  final out = <int>{};
  for (final part in t.split(',')) {
    final p = part.trim();
    if (p.isEmpty) continue;
    final m = RegExp(r'^(\d+)\s*(?:-\s*(\d+))?$').firstMatch(p);
    if (m == null) throw FormatException('Invalid range "$p"');
    final a = int.parse(m.group(1)!);
    final b = m.group(2) == null ? a : int.parse(m.group(2)!);
    if (a < 1 || b < a || b > pageCount) {
      throw FormatException('Pages must be between 1 and $pageCount');
    }
    for (var i = a; i <= b; i++) {
      out.add(i - 1);
    }
  }
  if (out.isEmpty) throw const FormatException('No pages selected');
  return out.toList()..sort();
}
