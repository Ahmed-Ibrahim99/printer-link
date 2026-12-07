// User flows through the Wi-Fi screens, with an in-memory network printer
// (IPP + eSCL answered without real sockets).
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:printlink/data/app_store.dart';
import 'package:printlink/main.dart';
import 'package:printlink/net/discovery.dart';
import 'package:printlink/net/http_transport.dart';
import 'package:printlink/net/network_printer.dart';
import 'package:printlink/print/print_source.dart';
import 'package:printlink/printer/printer_controller.dart';
import 'package:printlink/ui/add_ip_screen.dart';
import 'package:printlink/ui/preview_screen.dart';
import 'package:printlink/ui/printers_screen.dart';
import 'package:printlink/ui/scan_screen.dart';
import 'package:printlink/ui/widgets.dart';
import 'package:printlink/ui/wifi_printers_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_network.dart';
import 'support/memory_printer.dart';

final office = NetworkPrinter(host: '10.0.0.5', name: 'HP Office', ippPort: 631, esclPort: 80, uuid: 'office');
final canon = NetworkPrinter(host: '10.0.0.6', name: 'Canon G3010', ippPort: 631, uuid: 'canon');

class _Check extends PrinterDiscovery {
  _Check(this.answer) : super(FakeNetPlatform(), subnetProbe: false);
  final NetworkPrinter? answer;
  final asked = <(String, String)>[];
  @override
  Future<NetworkPrinter?> checkAddress(String host, {String protocol = 'auto', String? name}) async {
    asked.add((host, protocol));
    return answer?.copyWith(host: host);
  }
}

class _Fixed extends PrinterDiscovery {
  _Fixed(this.list) : super(FakeNetPlatform(), subnetProbe: false);
  final List<NetworkPrinter> list;
  @override
  Stream<List<NetworkPrinter>> search({Duration duration = const Duration(seconds: 15)}) => Stream.value(list);
}

void main() {
  late IppUsbPrinter device;
  late Directory docs;

  setUp(() {
    device = IppUsbPrinter();
    docs = Directory.systemTemp.createTempSync('printlink_screens');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (c) async => docs.path,
    );
  });
  tearDown(() => docs.deleteSync(recursive: true));

  Future<(PrinterController, AppStore)> setup(WidgetTester t, {List<NetworkPrinter> saved = const []}) async {
    return await t.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      final store = await AppStore.open();
      for (final p in saved.reversed) {
        await store.savePrinter(p, makeDefault: false);
      }
      final printer = PrinterController(
        MemoryPrinterApi(),
        netPlatform: FakeNetPlatform(),
        defaultNetwork: () => null,
        onNetworkConnected: store.savePrinter,
        // every "network" request is answered by the in-memory device
        httpFactory: (h, p, tls) => UsbHttpTransport(device),
      );
      await printer.start();
      return (printer, store);
    }) as (PrinterController, AppStore);
  }

  Future<void> pumpApp(WidgetTester t, PrinterController p, AppStore s) async {
    t.view.physicalSize = const Size(1080, 3300);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(PrintLinkApp(printer: p, store: s, googleFonts: false));
    await t.pump();
  }

  Future<void> settle(WidgetTester t, {int rounds = 8}) async {
    for (var i = 0; i < rounds; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  void push(WidgetTester t, Widget w) =>
      t.state<NavigatorState>(find.byType(Navigator)).push(MaterialPageRoute(builder: (_) => w));

  testWidgets('scan from the feeder over Wi-Fi, then print the pages', (t) async {
    final (p, s) = await setup(t);
    await t.runAsync(() => p.connectNetwork(office));
    expect(p.canScan, isTrue);
    await pumpApp(t, p, s);
    push(t, const ScanScreen());
    await settle(t);
    expect(find.text('Feeder'), findsOneWidget, reason: 'scanner has a document feeder');

    await t.tap(find.text('Feeder'));
    await t.pump();
    expect(find.text('Load pages in the feeder'), findsOneWidget);
    expect(find.text('2‑sided'), findsOneWidget);
    await t.ensureVisible(find.text('2‑sided'));
    await t.tap(find.text('2‑sided'));
    await t.ensureVisible(find.text('Colour').last);
    await t.pump();
    await t.tap(find.text('Colour').last);
    await t.pump();

    await t.tap(find.widgetWithText(LlButton, 'Scan'));
    await settle(t, rounds: 20);
    expect(device.scanSettings.single, contains('<scan:Duplex>true</scan:Duplex>'));
    expect(device.scanSettings.single, contains('RGB24'));
    expect(find.text('2 pages'), findsOneWidget);
    expect(find.text('Scan again'), findsOneWidget);
    expect(docs.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.jpg')), hasLength(2));

    await t.tap(find.text('Print'));
    await settle(t, rounds: 12);
    expect(find.byType(PreviewScreen), findsOneWidget);
    p.dispose();
  });

  testWidgets('add a printer by IP address', (t) async {
    final (p, s) = await setup(t);
    await pumpApp(t, p, s);

    // nothing answers
    push(t, AddIpScreen(discovery: _Check(null)));
    await settle(t);
    await t.tap(find.text('Test connection'));
    await settle(t);
    expect(find.textContaining('Enter an address'), findsOneWidget, reason: 'empty field is rejected');
    await t.enterText(find.byKey(const ValueKey('ip-field')), '10.0.0.9');
    await t.tap(find.text('Test connection'));
    await settle(t);
    expect(find.textContaining('No printer answered at 10.0.0.9'), findsOneWidget);
    t.state<NavigatorState>(find.byType(Navigator)).pop();
    await settle(t);

    final check = _Check(office.copyWith(model: 'HP OfficeJet Pro 8020', manual: true));
    push(t, AddIpScreen(discovery: check));
    await settle(t);
    await t.enterText(find.byKey(const ValueKey('ip-field')), 'ipp://10.0.0.5/ipp/print');
    await t.tap(find.text('IPP'));
    await t.enterText(find.byType(TextField).last, 'Office printer');
    await t.tap(find.text('Test connection'));
    await settle(t);
    expect(check.asked.single, ('10.0.0.5', 'ipp'), reason: 'scheme and path are stripped');
    expect(find.text('Printer answered'), findsOneWidget);

    await t.tap(find.text('Add printer'));
    await settle(t, rounds: 12);
    expect(p.isNetwork, isTrue);
    expect(p.displayName, 'Office printer');
    expect(s.savedPrinters.single.name, 'Office printer');
    expect(find.text('Office printer added'), findsOneWidget);
    expect(find.text('PrintLink'), findsOneWidget, reason: 'back on Home');
    p.dispose();
  });

  testWidgets('pick a printer from the Wi-Fi list', (t) async {
    final (p, s) = await setup(t);
    await pumpApp(t, p, s);
    push(t, WifiPrintersScreen(discovery: _Fixed([office, canon])));
    await settle(t);
    expect(find.text('On your Wi‑Fi · 2 found'.toUpperCase()), findsOneWidget);
    await t.tap(find.text('Canon G3010'));
    await settle(t, rounds: 12);
    expect(p.isReady, isTrue);
    expect(p.network!.host, '10.0.0.6');
    expect(s.defaultNetworkPrinter!.host, '10.0.0.6');
    expect(find.text('Wi‑Fi · Driverless (IPP)'), findsOneWidget, reason: 'Home shows the Wi-Fi printer');
    p.dispose();
  });

  testWidgets('saved printers: use, default, rename, forget', (t) async {
    final (p, s) = await setup(t, saved: [office, canon]);
    await pumpApp(t, p, s);
    expect(find.text('Plug in a USB printer or add a Wi‑Fi printer'), findsOneWidget);
    await t.tap(find.text('No printer connected'));
    await settle(t);
    expect(find.byType(PrintersScreen), findsOneWidget, reason: 'saved printers open the list');

    // make Canon the default
    await t.tap(find.byTooltip('More').last);
    await settle(t);
    await t.tap(find.text('Use by default'));
    await settle(t);
    expect(s.defaultNetworkPrinter!.name, 'Canon G3010');

    // rename HP
    await t.tap(find.byTooltip('More').first);
    await settle(t);
    await t.tap(find.text('Rename'));
    await settle(t);
    await t.enterText(find.byType(TextField), 'Upstairs');
    await t.tap(find.text('Save'));
    await settle(t);
    expect(find.text('Upstairs'), findsOneWidget);

    // connect to it
    await t.tap(find.text('Upstairs'));
    await settle(t, rounds: 12);
    expect(p.isReady, isTrue);
    expect(find.text('IN USE'), findsOneWidget);

    // forget the one in use: it is disconnected too
    await t.longPress(find.text('Upstairs'));
    await settle(t);
    await t.tap(find.text('Forget this printer'));
    await settle(t);
    expect(s.savedPrinters.map((p) => p.name), ['Canon G3010']);
    expect(p.isNetwork, isFalse);
    p.dispose();
  });

  testWidgets('2-sided option appears for duplex printers', (t) async {
    final (p, s) = await setup(t);
    device.duplex = true;
    await t.runAsync(() => p.connectNetwork(office));
    await pumpApp(t, p, s);
    push(t, PreviewScreen(source: TestPageSource(printerName: 'HP')));
    await settle(t);
    await t.scrollUntilVisible(find.text('Sides'), 200, scrollable: find.byType(Scrollable).last);
    expect(find.text('2‑sided'), findsOneWidget);
    p.dispose();
  });
}
