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
import 'package:material_ui/material_ui.dart';
import 'package:printlink/data/app_store.dart';
import 'package:printlink/main.dart';
import 'package:printlink/net/discovery.dart';
import 'package:printlink/net/network_printer.dart';
import 'package:printlink/print/page_encoder.dart';
import 'package:printlink/print/print_job.dart';
import 'package:printlink/print/print_settings.dart';
import 'package:printlink/print/print_source.dart';
import 'package:printlink/printer/printer_controller.dart';
import 'package:printlink/printer/usb_printer.dart';
import 'package:printlink/ui/add_ip_screen.dart';
import 'package:printlink/ui/add_printer_screen.dart';
import 'package:printlink/ui/connect_screen.dart';
import 'package:printlink/ui/help_screen.dart';
import 'package:printlink/ui/note_screen.dart';
import 'package:printlink/ui/preview_screen.dart';
import 'package:printlink/ui/printer_screen.dart';
import 'package:printlink/ui/printers_screen.dart';
import 'package:printlink/ui/printing_screen.dart';
import 'package:printlink/ui/scan_screen.dart';
import 'package:printlink/ui/wifi_direct_screen.dart';
import 'package:printlink/ui/wifi_printers_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_network.dart';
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

  Future<(PrinterController, AppStore)> setup(MemoryPrinterApi api, {bool history = false, bool dark = false}) async {
    SharedPreferences.setMockInitialValues(dark ? {'appearance': 'dark'} : {});
    final store = await AppStore.open();
    if (history) {
      await store.addRecent(
        RecentJob(
          title: 'Family photo.jpg',
          kind: SourceKind.photo,
          pages: 1,
          time: DateTime.now().subtract(const Duration(days: 1)),
          ok: true,
        ),
      );
      await store.addRecent(
        RecentJob(
          title: 'Invoice_March.pdf',
          kind: SourceKind.pdf,
          pages: 3,
          time: DateTime.now().subtract(const Duration(minutes: 2)),
          ok: true,
        ),
      );
    }
    final printer = PrinterController(api);
    await printer.start();
    return (printer, store);
  }

  Future<void> pump(WidgetTester t, PrinterController p, AppStore s, {double height = 800}) async {
    t.view.physicalSize = Size(360 * 3, height * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: PrintLinkApp(printer: p, store: s, googleFonts: false),
      ),
    );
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
      fontFamily: 'Roboto',
    );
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
      encoder: (r) async => encodePageSync(r),
    );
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
      encoder: (r) async => encodePageSync(r),
    );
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
    await t.enterText(
      find.byType(TextField).at(1),
      '• Milk and eggs\n• Printer paper (A4, 80 g)\n• Batteries AA\n• Call the plumber at 5 pm\n\nRemember: pick up the kids at 3:30.',
    );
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

  testWidgets('09 dark home', (t) async {
    final api = MemoryPrinterApi(devices: [MemoryPrinterApi.p1102()], deviceId: MemoryPrinterApi.p1102Id);
    final (p, s) = await t.runAsync(() => setup(api, history: true, dark: true)) as (PrinterController, AppStore);
    await pump(t, p, s, height: 920);
    await shot(t, '09_dark_home');
    p.dispose();
  });

  testWidgets('10 dark printer', (t) async {
    final api = MemoryPrinterApi(devices: [MemoryPrinterApi.p1102()], deviceId: MemoryPrinterApi.p1102Id);
    final (p, s) = await t.runAsync(() => setup(api, dark: true)) as (PrinterController, AppStore);
    await pump(t, p, s, height: 1100);
    push(t, const PrinterScreen());
    await settle(t);
    await shot(t, '10_dark_printer');
    p.dispose();
  });

  MemoryPrinterApi canonApi() => MemoryPrinterApi(
    devices: [
      UsbDeviceInfo(
        name: '/dev/bus/usb/001/007',
        vendorId: 0x04a9,
        productId: 0x172b,
        manufacturer: 'Canon',
        product: 'MP140 series',
        hasPermission: true,
        isPrinter: true,
        hasMassStorage: false,
        hasScanner: true,
      ),
    ],
    deviceId: 'MFG:Canon;CMD:BJL,BJRaster3,BSCCe;MDL:MP140 series;CLS:PRINTER;DES:Canon MP140 series;',
  );

  testWidgets('11 scan screen', (t) async {
    final (p, s) = await t.runAsync(() => setup(canonApi())) as (PrinterController, AppStore);
    await pump(t, p, s);
    push(t, const ScanScreen());
    await settle(t);
    await shot(t, '11_scan');
    p.dispose();
  });

  testWidgets('12 canon preview with colour', (t) async {
    final (p, s) = await t.runAsync(() => setup(canonApi(), dark: true)) as (PrinterController, AppStore);
    await pump(t, p, s, height: 1250);
    push(t, PreviewScreen(source: TestPageSource(printerName: 'Canon MP140')));
    await settle(t);
    for (var i = 0; i < 3; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await t.pump(const Duration(milliseconds: 100));
    }
    await shot(t, '12_canon_preview_dark');
    p.dispose();
  });

  testWidgets('13 canon home', (t) async {
    final (p, s) = await t.runAsync(() => setup(canonApi())) as (PrinterController, AppStore);
    await pump(t, p, s, height: 920);
    await shot(t, '13_canon_home');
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

  // ------------------------------------------------------------ Wi-Fi

  Future<(PrinterController, AppStore)> setupNet(FakeNetPlatform net, {List<NetworkPrinter> saved = const []}) async {
    SharedPreferences.setMockInitialValues({});
    final store = await AppStore.open();
    for (final p in saved.reversed) {
      await store.savePrinter(p, makeDefault: false);
    }
    final printer = PrinterController(MemoryPrinterApi(), netPlatform: net, defaultNetwork: () => null);
    await printer.start();
    return (printer, store);
  }

  final office = NetworkPrinter(
    host: '192.168.1.34',
    name: 'HP OfficeJet Pro 8020 [A1B2C3]',
    model: 'HP OfficeJet Pro 8020 series',
    ippPort: 631,
    esclPort: 80,
    formats: const ['image/pwg-raster'],
    color: true,
    duplex: true,
  );
  final canonG = NetworkPrinter(
    host: '192.168.1.51',
    name: 'Canon G3010 series',
    ippPort: 631,
    esclPort: 80,
    formats: const ['image/urf'],
    color: true,
  );
  final epson = NetworkPrinter(
    host: '192.168.1.60',
    name: 'EPSON L3250 Series',
    ippPort: 631,
    esclPort: 443,
    esclTls: true,
    formats: const ['image/pwg-raster'],
    color: true,
  );
  final brother = NetworkPrinter(
    host: '192.168.1.72',
    name: 'Brother HL-L2350DW',
    ippPort: 631,
    rawPort: 9100,
    color: false,
    duplex: true,
  );
  final direct = NetworkPrinter(
    host: '192.168.223.1',
    name: 'DIRECT-6A-HP DeskJet 2700',
    ippPort: 631,
    direct: true,
    color: true,
  );

  testWidgets('14 add printer', (t) async {
    final (p, s) = await t.runAsync(() => setupNet(FakeNetPlatform())) as (PrinterController, AppStore);
    await pump(t, p, s);
    push(t, const AddPrinterScreen());
    await settle(t);
    await shot(t, '14_add_printer');
    expect(find.text('Wi‑Fi network'), findsOneWidget);
    p.dispose();
  });

  testWidgets('15 wifi searching', (t) async {
    final (p, s) = await t.runAsync(() => setupNet(FakeNetPlatform())) as (PrinterController, AppStore);
    await pump(t, p, s);
    final c = StreamController<List<NetworkPrinter>>();
    push(t, WifiPrintersScreen(discovery: _FixedDiscovery(c.stream)));
    await settle(t);
    c.add([office]);
    await settle(t);
    await shot(t, '15_wifi_searching');
    expect(find.text('Looking for printers…'), findsOneWidget);
    expect(find.text('HP OfficeJet Pro 8020 [A1B2C3]'), findsOneWidget); // name given as-is
    await c.close();
    p.dispose();
  });

  testWidgets('16 wifi found', (t) async {
    final (p, s) = await t.runAsync(() => setupNet(FakeNetPlatform())) as (PrinterController, AppStore);
    await pump(t, p, s, height: 900);
    push(t, WifiPrintersScreen(discovery: _FixedDiscovery(Stream.value([office, canonG, epson, brother, direct]))));
    await settle(t);
    await shot(t, '16_wifi_found');
    expect(find.text('Wi‑Fi Direct'), findsWidgets);
    expect(find.text('192.168.1.72 · RAW 9100'), findsNothing); // has IPP too
    p.dispose();
  });

  testWidgets('17 wifi none found and not on wifi', (t) async {
    final (p, s) = await t.runAsync(() => setupNet(FakeNetPlatform())) as (PrinterController, AppStore);
    await pump(t, p, s);
    push(t, WifiPrintersScreen(discovery: _FixedDiscovery(const Stream.empty())));
    await settle(t);
    await shot(t, '17a_wifi_none');
    expect(find.text('No printers found'), findsOneWidget);
    p.dispose();

    final net = FakeNetPlatform(wifi: WifiState.none);
    final (p2, s2) = await t.runAsync(() => setupNet(net)) as (PrinterController, AppStore);
    await pump(t, p2, s2);
    push(t, const WifiPrintersScreen());
    await settle(t);
    await shot(t, '17b_wifi_off');
    expect(find.text('Turn on Wi‑Fi'), findsOneWidget);
    await t.tap(find.text('Open Wi‑Fi settings'));
    await settle(t);
    expect(net.settingsOpened, 1);
    p2.dispose();
  });

  testWidgets('18 add by ip and wifi direct', (t) async {
    final (p, s) = await t.runAsync(() => setupNet(FakeNetPlatform())) as (PrinterController, AppStore);
    await pump(t, p, s);
    push(t, const AddIpScreen());
    await settle(t);
    await t.enterText(find.byKey(const ValueKey('ip-field')), '192.168.1.34');
    await t.pump();
    await shot(t, '18_add_ip');
    await t.tap(find.text('Add by IP address')); // dismiss keyboard focus noop
    push(t, const WifiDirectScreen());
    await settle(t);
    await shot(t, '19_wifi_direct');
    p.dispose();
  });

  testWidgets('20 printers list', (t) async {
    final (p, s) = await t.runAsync(
      () => setupNet(
        FakeNetPlatform(),
        saved: [
          office,
          canonG,
          brother.copyWith(name: 'Office printer (Brother)', manual: true),
        ],
      ),
    ) as (PrinterController, AppStore);
    await pump(t, p, s, height: 900);
    push(t, const PrintersScreen());
    await settle(t);
    await shot(t, '20_printers');
    expect(find.text('Saved Wi‑Fi printers'.toUpperCase()), findsOneWidget);
    p.dispose();
  });

  testWidgets('21 home, details and scan with a Wi-Fi printer', (t) async {
    HttpOverrides.global = null;
    final ipp =
        await t.runAsync(() => FakeIppPrinter(reasons: ['marker-supply-low-warning']).start()) as FakeIppPrinter;
    final escl = await t.runAsync(() => FakeEsclScanner().start()) as FakeEsclScanner;
    final (p, s) = await t.runAsync(() => setupNet(FakeNetPlatform())) as (PrinterController, AppStore);
    await t.runAsync(
      () => p.connectNetwork(
        NetworkPrinter(
          host: '127.0.0.1',
          name: 'HP OfficeJet Pro 8020 [A1B2C3]',
          ippPort: ipp.port,
          esclPort: escl.port,
        ),
      ),
    );
    expect(p.isReady, isTrue, reason: p.error);
    await pump(t, p, s, height: 920);
    await shot(t, '21_home_wifi');
    expect(find.text('Wi‑Fi · Driverless (IPP)'), findsOneWidget);
    expect(find.text('Scan'), findsOneWidget);

    push(t, const PrinterScreen());
    await settle(t);
    await t.pump(const Duration(milliseconds: 100));
    await shot(t, '22_printer_wifi');

    push(t, const ScanScreen());
    for (var i = 0; i < 10; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
      await t.pump(const Duration(milliseconds: 100));
    }
    await shot(t, '23_scan_wifi');
    expect(find.text('Feeder'), findsOneWidget);
    p.dispose();
    await t.runAsync(() async {
      await ipp.stop();
      await escl.stop();
    });
  });
}

class _FixedDiscovery extends PrinterDiscovery {
  _FixedDiscovery(this.stream) : super(FakeNetPlatform(), subnetProbe: false);
  final Stream<List<NetworkPrinter>> stream;
  @override
  Stream<List<NetworkPrinter>> search({Duration duration = const Duration(seconds: 15)}) => stream;
}
