import 'package:flutter_test/flutter_test.dart';
import 'package:laserlink/data/app_store.dart';
import 'package:laserlink/main.dart';
import 'package:laserlink/print/print_source.dart';
import 'package:laserlink/printer/printer_controller.dart';
import 'package:laserlink/ui/note_screen.dart';
import 'package:laserlink/ui/preview_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/memory_printer.dart';

Future<(PrinterController, AppStore)> setup(MemoryPrinterApi api) async {
  SharedPreferences.setMockInitialValues({});
  final store = await AppStore.open();
  final printer = PrinterController(api);
  await printer.start();
  return (printer, store);
}

Future<void> pumpApp(WidgetTester tester, PrinterController printer, AppStore store) async {
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(LaserLinkApp(printer: printer, store: store, googleFonts: false));
  await tester.pump(const Duration(milliseconds: 100));
}

/// Advances time in small steps (pumpAndSettle never ends: some indicators animate forever).
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('home shows connected printer and quick actions', (tester) async {
    final api = MemoryPrinterApi(devices: [MemoryPrinterApi.p1102()], deviceId: MemoryPrinterApi.p1102Id);
    final (printer, store) = await tester.runAsync(() => setup(api)) as (PrinterController, AppStore);
    await pumpApp(tester, printer, store);

    expect(find.text('LaserLink'), findsOneWidget);
    expect(find.text('HP LaserJet P1102'), findsOneWidget);
    expect(find.text('Ready'), findsOneWidget);
    expect(find.text('USB · HP ZjStream'), findsOneWidget);
    for (final t in ['Photos', 'Documents', 'Quick note', 'Scan & print']) {
      expect(find.text(t), findsOneWidget);
    }
    expect(find.text('Your printed documents will show up here.'), findsOneWidget);
    printer.dispose();
  });

  testWidgets('without printer, tapping the card opens Connect screen', (tester) async {
    final api = MemoryPrinterApi();
    final (printer, store) = await tester.runAsync(() => setup(api)) as (PrinterController, AppStore);
    await pumpApp(tester, printer, store);

    expect(find.text('Not connected'), findsOneWidget);
    expect(find.text('No printer connected'), findsOneWidget);
    await tester.tap(find.text('Plug in any USB printer'));
    await settle(tester);
    expect(find.text('Plug in your printer'), findsOneWidget);
    expect(find.text('Search for printer'), findsOneWidget);

    // plug the printer in and search
    api.devices = [MemoryPrinterApi.p1102()];
    api.deviceId = MemoryPrinterApi.p1102Id;
    await tester.tap(find.text('Search for printer'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await settle(tester);
    expect(printer.isReady, isTrue);
    expect(find.text('HP LaserJet P1102 is connected'), findsOneWidget);
    printer.dispose();
  });

  testWidgets('quick note leads to preview with settings and a print button', (tester) async {
    final api = MemoryPrinterApi(devices: [MemoryPrinterApi.p1102()], deviceId: MemoryPrinterApi.p1102Id);
    final (printer, store) = await tester.runAsync(() => setup(api)) as (PrinterController, AppStore);
    await pumpApp(tester, printer, store);

    await tester.tap(find.text('Quick note'));
    await settle(tester);
    expect(find.byType(NoteScreen), findsOneWidget);
    await tester.enterText(find.byType(TextField).at(0), 'Groceries');
    await tester.enterText(find.byType(TextField).at(1), 'Milk\nEggs');
    await tester.pump();
    await tester.tap(find.text('Preview & print'));
    await settle(tester);
    expect(find.byType(PreviewScreen), findsOneWidget);
    expect(find.text('Print 1 page'), findsOneWidget);
    expect(find.text('Copies'), findsOneWidget);
    expect(find.text('Paper size'), findsOneWidget);

    // copies stepper updates the button
    await tester.tap(find.bySemanticsLabel('More'));
    await tester.pump();
    expect(find.text('Print 2 pages'), findsOneWidget);
    printer.dispose();
  });

  testWidgets('preview without printer asks to connect', (tester) async {
    final api = MemoryPrinterApi();
    final (printer, store) = await tester.runAsync(() => setup(api)) as (PrinterController, AppStore);
    await tester.pumpWidget(LaserLinkApp(printer: printer, store: store, googleFonts: false));
    final nav = tester.state<NavigatorState>(find.byType(Navigator));
    nav.push(MaterialPageRoute(builder: (_) => PreviewScreen(source: TestPageSource(printerName: 'x'))));
    await settle(tester);
    expect(find.text('Connect printer to print'), findsOneWidget);
    printer.dispose();
  });
}
