// Renders every screen with real fonts into build/screens/*.png so the UI can
// be reviewed against the Figma design without a device.
//
//   flutter test test/screenshots_test.dart
@Tags(['screenshots'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:laserlink/data/app_store.dart';
import 'package:laserlink/main.dart';
import 'package:laserlink/print/page_encoder.dart';
import 'package:laserlink/print/print_job.dart';
import 'package:laserlink/print/print_settings.dart';
import 'package:laserlink/print/print_source.dart';
import 'package:laserlink/printer/printer_controller.dart';
import 'package:laserlink/ui/connect_screen.dart';
import 'package:laserlink/ui/help_screen.dart';
import 'package:laserlink/ui/note_screen.dart';
import 'package:laserlink/ui/preview_screen.dart';
import 'package:laserlink/ui/printer_screen.dart';
import 'package:laserlink/ui/printing_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/memory_printer.dart';

const _fontDir = 'D:/dev/Flutter/flutter/bin/cache/artifacts/material_fonts';

Future<void> _loadFonts() async {
  Future<ByteData> f(String n) async => ByteData.sublistView(File('$_fontDir/$n').readAsBytesSync());
  final roboto = FontLoader('Roboto');
  for (final n in ['roboto-regular.ttf', 'roboto-medium.ttf', 'roboto-bold.ttf', 'roboto-black.ttf']) {
    roboto.addFont(f(n));
  }
  await roboto.load();
  final icons = FontLoader('MaterialIcons')..addFont(f('materialicons-regular.otf'));
  await icons.load();
}

class _SlowPrinter extends MemoryPrinterApi {
  _SlowPrinter() : super(devices: [MemoryPrinterApi.p1102()], deviceId: MemoryPrinterApi.p1102Id);
  final gate = Completer<void>();
  int calls = 0;
  @override
  Future<int> write(Uint8List data, {int timeoutMs = 120000}) async {
    calls++;
    if (calls > 2) await gate.future; // freeze mid-page
    received.add(data);
    return data.length;
  }
}

void main() {
  final out = Directory('build/screens')..createSync(recursive: true);
  final boundary = GlobalKey();

  setUpAll(() async {
    if (!Directory(_fontDir).existsSync()) return;
    await _loadFonts();
  });

  Future<(PrinterController, AppStore)> setup(MemoryPrinterApi api, {bool history = false}) async {
    SharedPreferences.setMockInitialValues({});
    final store = await AppStore.open();
    if (history) {
      await store.addRecent(RecentJob(
          title: 'Family photo.jpg',
          kind: SourceKind.photo,
          pages: 1,
          time: DateTime.now().subtract(const Duration(days: 1)),
          ok: true));
      await store.addRecent(RecentJob(
          title: 'Invoice_March.pdf',
          kind: SourceKind.pdf,
          pages: 3,
          time: DateTime.now().subtract(const Duration(minutes: 2)),
          ok: true));
    }
    final printer = PrinterController(api);
    await printer.start();
    return (printer, store);
  }

  Future<void> pump(WidgetTester t, PrinterController p, AppStore s, {double height = 800}) async {
    t.view.physicalSize = Size(360 * 3, height * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(RepaintBoundary(key: boundary, child: LaserLinkApp(printer: p, store: s, googleFonts: false)));
    await t.pump(const Duration(milliseconds: 100));
  }

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 12; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> shot(WidgetTester t, String name) async {
    await t.runAsync(() async {
      final ro = boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final ui.Image img = await ro.toImage(pixelRatio: 1.5);
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      File('${out.path}/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
      img.dispose();
    });
  }

  void push(WidgetTester t, Widget w) =>
      t.state<NavigatorState>(find.byType(Navigator)).push(MaterialPageRoute(builder: (_) => w));

  testWidgets('01 home', (t) async {
    final api = MemoryPrinterApi(devices: [MemoryPrinterApi.p1102()], deviceId: MemoryPrinterApi.p1102Id);
    final (p, s) = await t.runAsync(() => setup(api, history: true)) as (PrinterController, AppStore);
    await pump(t, p, s, height: 920);
    await shot(t, '01_home');
    p.dispose();
  });

  testWidgets('01b home not connected', (t) async {
    final (p, s) = await t.runAsync(() => setup(MemoryPrinterApi())) as (PrinterController, AppStore);
    await pump(t, p, s);
    await shot(t, '01b_home_offline');
    p.dispose();
  });

  testWidgets('02 connect', (t) async {
    final (p, s) = await t.runAsync(() => setup(MemoryPrinterApi())) as (PrinterController, AppStore);
    await pump(t, p, s);
    push(t, const ConnectScreen());
    await settle(t);
    await shot(t, '02_connect');
    p.dispose();
  });

  testWidgets('03 preview', (t) async {
    final api = MemoryPrinterApi(devices: [MemoryPrinterApi.p1102()], deviceId: MemoryPrinterApi.p1102Id);
    final (p, s) = await t.runAsync(() => setup(api)) as (PrinterController, AppStore);
    await pump(t, p, s, height: 1100);
    final note = TextNoteSource(
        noteTitle: 'Shopping list',
        body: List.generate(70, (i) => '• Item ${i + 1}: milk, eggs, printer paper (A4, 80 g)').join('\n'),
        fontFamily: 'Roboto');
    push(t, PreviewScreen(source: note));
    await settle(t);
    // let the page previews render
    for (var i = 0; i < 4; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await t.pump(const Duration(milliseconds: 100));
    }
    await shot(t, '03_preview');
    p.dispose();
  });

  testWidgets('04 printing', (t) async {
    final api = _SlowPrinter();
    final (p, s) = await t.runAsync(() => setup(api)) as (PrinterController, AppStore);
    await pump(t, p, s);
    final job = PrintJob(
        source: TestPageSource(printerName: 'HP LaserJet P1102'),
        settings: const PrintSettings(copies: 3),
        printer: p,
        encoder: (r) async => encodePageSync(r));
    push(t, PrintingScreen(job: job));
    await settle(t);
    for (var i = 0; i < 30 && api.calls <= 2; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await t.pump(const Duration(milliseconds: 50));
    }
    await settle(t);
    await shot(t, '04_printing');
    expect(job.phase, isNot(JobPhase.failed));
    api.gate.complete();
    await t.runAsync(() => Future<void>.delayed(const Duration(seconds: 2)));
    p.dispose();
  });

  testWidgets('05 done', (t) async {
    final api = MemoryPrinterApi(devices: [MemoryPrinterApi.p1102()], deviceId: MemoryPrinterApi.p1102Id);
    final (p, s) = await t.runAsync(() => setup(api)) as (PrinterController, AppStore);
    await pump(t, p, s);
    final job = PrintJob(
        source: TestPageSource(printerName: 'HP LaserJet P1102'),
        settings: const PrintSettings(),
        printer: p,
        encoder: (r) async => encodePageSync(r));
    push(t, PrintingScreen(job: job));
    for (var i = 0; i < 40 && !job.isFinished; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await t.pump(const Duration(milliseconds: 50));
    }
    await settle(t);
    expect(job.phase, JobPhase.done, reason: job.message);
    await shot(t, '05_done');
    p.dispose();
  });

  testWidgets('06 note', (t) async {
    final (p, s) = await t.runAsync(() => setup(MemoryPrinterApi())) as (PrinterController, AppStore);
    await pump(t, p, s);
    push(t, const NoteScreen());
    await settle(t);
    await t.enterText(find.byType(TextField).at(0), 'Shopping list');
    await t.enterText(find.byType(TextField).at(1),
        '• Milk and eggs\n• Printer paper (A4, 80 g)\n• Batteries AA\n• Call the plumber at 5 pm\n\nRemember: pick up the kids at 3:30.');
    FocusManager.instance.primaryFocus?.unfocus();
    await settle(t);
    await shot(t, '06_note');
    p.dispose();
  });

  testWidgets('07 printer', (t) async {
    final api = MemoryPrinterApi(devices: [MemoryPrinterApi.p1102()], deviceId: MemoryPrinterApi.p1102Id);
    final (p, s) = await t.runAsync(() => setup(api)) as (PrinterController, AppStore);
    await pump(t, p, s, height: 1000);
    push(t, const PrinterScreen());
    await settle(t);
    await shot(t, '07_printer');
    p.dispose();
  });

  testWidgets('08 help', (t) async {
    final (p, s) = await t.runAsync(() => setup(MemoryPrinterApi())) as (PrinterController, AppStore);
    await pump(t, p, s);
    push(t, const HelpScreen());
    await settle(t);
    await shot(t, '08_help');
    p.dispose();
  });
}
