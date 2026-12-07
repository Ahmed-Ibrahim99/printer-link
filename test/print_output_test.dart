// Produces real print jobs (photo + test page) through the complete pipeline
// and saves them to build/jobs/*.zjs for inspection with tool/zjs_to_png.dart.
@Tags(['screenshots'])
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:printlink/print/page_encoder.dart';
import 'package:printlink/print/print_job.dart';
import 'package:printlink/print/print_settings.dart';
import 'package:printlink/print/print_source.dart';
import 'package:printlink/printer/mono_bitmap.dart';
import 'package:printlink/printer/printer_controller.dart';

import 'support/memory_printer.dart';

const _fontDir = 'D:/dev/Flutter/flutter/bin/cache/artifacts/material_fonts';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final out = Directory('build/jobs')..createSync(recursive: true);

  setUpAll(() async {
    if (!Directory(_fontDir).existsSync()) return;
    final roboto = FontLoader('Roboto');
    for (final n in ['roboto-regular.ttf', 'roboto-medium.ttf', 'roboto-bold.ttf', 'roboto-black.ttf']) {
      roboto.addFont(Future.value(ByteData.sublistView(File('$_fontDir/$n').readAsBytesSync())));
    }
    await roboto.load();
  });

  Future<void> printTo(String name, PrintSource src, PrintSettings s) async {
    final api = MemoryPrinterApi(devices: [MemoryPrinterApi.p1102()], deviceId: MemoryPrinterApi.p1102Id);
    final printer = PrinterController(api);
    await printer.start();
    final job = PrintJob(source: src, settings: s, printer: printer, encoder: (r) async => encodePageSync(r));
    await job.run();
    expect(job.phase, JobPhase.done, reason: job.message);
    File('${out.path}/$name.zjs').writeAsBytesSync(api.received.toBytes());
    printer.dispose();
  }

  test('photo (landscape, auto-rotated) in photo mode', () async {
    // synthetic landscape "photo": sky gradient, sun, hills, a face-like disc
    const w = 1600, h = 1000;
    final im = img.Image(width: w, height: h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        var v = (90 + 140 * y / h).round(); // sky
        final hill = h * 0.65 + 80 * math.sin(x / 180);
        if (y > hill) v = (60 + 50 * (x / w)).round(); // dark hills
        if (math.pow(x - 1200, 2) + math.pow(y - 260, 2) < 110 * 110) v = 245; // sun
        if (math.pow(x - 450, 2) + math.pow(y - 520, 2) < 160 * 160) {
          v = (200 - 120 * math.sqrt(math.pow(x - 450, 2) + math.pow(y - 520, 2)) / 160).round(); // shaded ball
        }
        im.setPixelRgb(x, y, v, (v * 0.95).round(), (v * 0.9).round());
      }
    }
    final f = File('${out.path}/photo.png')..writeAsBytesSync(img.encodePng(im));
    final src = await ImageFileSource.open([f]);
    await printTo('photo', src, PrintSettings(halftone: src.defaultHalftone));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('test page in text mode', () async {
    await printTo(
      'testpage',
      TestPageSource(printerName: 'HP LaserJet P1102', details: {'Connection': 'USB 03F0:002A'}),
      const PrintSettings(halftone: HalftoneMode.document),
    );
  }, timeout: const Timeout(Duration(minutes: 3)));
}
