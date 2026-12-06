// Generates sample pages as PBM plus the ZjStream job LaserLink produces for
// them, so the output can be compared byte for byte with foo2zjs.
//
//   dart run tool/gen_samples.dart <outdir>
import 'dart:io';

import 'package:laserlink/printer/test_pattern.dart';
import 'package:laserlink/printer/zjs_writer.dart';

void main(List<String> args) {
  final dir = Directory(args.isEmpty ? 'build/samples' : args.first)..createSync(recursive: true);
  final stamp = DateTime(2026, 12, 6, 12, 0, 0);
  final cases = <(String, PaperSize, int, bool)>[
    ('a4', PaperSize.a4, 1, false),
    ('letter', PaperSize.letter, 2, false),
    ('a4_toner', PaperSize.a4, 3, true),
  ];
  for (final (name, paper, seed, toner) in cases) {
    final page = syntheticPage(paper.widthDots600, paper.heightDots600, seed: seed);
    File('${dir.path}/$name.pbm').writeAsBytesSync(page.toPbm());
    final w = ZjsWriter(ZjsJobOptions(paper: paper, tonerSave: toner), timestamp: stamp);
    w.beginDocument();
    w.addPage(padRight(page, (page.width + 127) & ~127), realWidth: page.width);
    File('${dir.path}/$name.zjs').writeAsBytesSync(w.endDocument());
    stdout.writeln('$name: ${page.width}x${page.height} written');
  }
  // a two page document from two different pages
  final p1 = syntheticPage(4960, 7016, seed: 4);
  final p2 = syntheticPage(4960, 7016, seed: 5);
  File('${dir.path}/two_1.pbm').writeAsBytesSync(p1.toPbm());
  File('${dir.path}/two_2.pbm').writeAsBytesSync(p2.toPbm());
  final w = ZjsWriter(const ZjsJobOptions(), timestamp: stamp)..beginDocument();
  w.addPage(padRight(p1, 4992), realWidth: 4960);
  w.addPage(padRight(p2, 4992), realWidth: 4960);
  File('${dir.path}/two.zjs').writeAsBytesSync(w.endDocument());
  stdout.writeln('two-page job written');
}
