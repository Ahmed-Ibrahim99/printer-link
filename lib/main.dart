import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_scope.dart';
import 'data/app_store.dart';
import 'net/discovery.dart';
import 'print/print_source.dart';
import 'printer/fake_usb_printer.dart';
import 'printer/printer_controller.dart';
import 'printer/usb_printer.dart';
import 'ui/home_screen.dart';
import 'ui/preview_screen.dart';
import 'ui/theme.dart';

/// Build with `--dart-define=PRINTLINK_FAKE_PRINTER=true` to use a simulated
/// P1102 (for emulators); jobs are then saved to the app's documents folder.
const bool kFakePrinter = bool.fromEnvironment('PRINTLINK_FAKE_PRINTER');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final store = await AppStore.open();
  final UsbPrinterApi api = kFakePrinter ? FakeUsbPrinterApi() : ChannelUsbPrinterApi();
  final printer = PrinterController(
    api,
    driverOverride: store.driverOverride,
    netPlatform: ChannelNetPlatform(),
    defaultNetwork: () => store.defaultNetworkPrinter,
    onNetworkConnected: store.savePrinter,
  );
  // Remember the last connected printer for the Home screen.
  printer.addListener(() {
    if (printer.isReady) store.rememberPrinter(printer.displayName, printer.driver.name);
  });
  runApp(PrintLinkApp(printer: printer, store: store));
  unawaited(printer.start());
}

class PrintLinkApp extends StatefulWidget {
  const PrintLinkApp({super.key, required this.printer, required this.store, this.googleFonts = true});

  final PrinterController printer;
  final AppStore store;
  final bool googleFonts;

  @override
  State<PrintLinkApp> createState() => _PrintLinkAppState();
}

class _PrintLinkAppState extends State<PrintLinkApp> with WidgetsBindingObserver {
  final _nav = GlobalKey<NavigatorState>();
  static const _share = MethodChannel('printlink/share');
  late ThemeData _theme;
  late Palette _palette;

  Palette _resolvePalette() {
    switch (widget.store.appearance) {
      case AppearanceMode.light:
        return Palette.light;
      case AppearanceMode.dark:
        return Palette.dark;
      case AppearanceMode.system:
        return WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark
            ? Palette.dark
            : Palette.light;
    }
  }

  void _applyPalette({bool rebuild = true}) {
    final p = _resolvePalette();
    if (!rebuild || p != _palette) {
      _palette = p;
      _theme = buildTheme(p);
      SystemChrome.setSystemUIOverlayStyle(overlayStyleFor(p));
    }
    if (!rebuild) return;
    setState(() {});
    // Many widgets read AppColors directly (some are const), so mark every
    // element dirty once to repaint the whole app in the new palette.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final root = _nav.currentContext;
      if (root == null) return;
      void mark(Element e) {
        e.markNeedsBuild();
        e.visitChildren(mark);
      }

      (context as Element).visitChildren(mark);
    });
  }

  @override
  void didChangePlatformBrightness() {
    if (widget.store.appearance == AppearanceMode.system) _applyPalette();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.store.removeListener(_onStore);
    super.dispose();
  }

  AppearanceMode? _lastAppearance;
  void _onStore() {
    if (_lastAppearance != widget.store.appearance) {
      _lastAppearance = widget.store.appearance;
      _applyPalette();
    }
  }

  @override
  void initState() {
    super.initState();
    loadAppFonts(googleFonts: widget.googleFonts);
    _palette = _resolvePalette();
    _applyPalette(rebuild: false);
    _lastAppearance = widget.store.appearance;
    widget.store.addListener(_onStore);
    WidgetsBinding.instance.addObserver(this);
    if (Platform.isAndroid) {
      _share.setMethodCallHandler((call) async {
        if (call.method == 'filesShared') await _openShared();
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => _openShared());
    }
  }

  Future<void> _openShared() async {
    List<Map<dynamic, dynamic>> files;
    try {
      files = await _share.invokeListMethod<Map<dynamic, dynamic>>('takeSharedFiles') ?? const [];
    } catch (_) {
      return;
    }
    if (files.isEmpty) return;
    final nav = _nav.currentState;
    if (nav == null) return;
    try {
      PrintSource src;
      final first = files.first;
      final mime = (first['mime'] as String? ?? '').toLowerCase();
      final path = first['path'] as String;
      if (mime.contains('pdf') || path.toLowerCase().endsWith('.pdf')) {
        src = await PdfSource.open(path, title: first['name'] as String?);
      } else {
        final images = files.where((f) => (f['mime'] as String? ?? '').startsWith('image/') || f == first);
        src = await ImageFileSource.open(
          images.map((f) => File(f['path'] as String)).toList(),
          title: files.length == 1 ? first['name'] as String? : null,
        );
      }
      nav.push(MaterialPageRoute(builder: (_) => PreviewScreen(source: src)));
    } catch (e) {
      final ctx = _nav.currentContext;
      if (ctx != null && ctx.mounted) {
        ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text('Could not open the shared file: $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) => AppScope(
    printer: widget.printer,
    store: widget.store,
    child: MaterialApp(
      navigatorKey: _nav,
      title: 'PrintLink',
      debugShowCheckedModeBanner: false,
      theme: _theme,
      home: const HomeScreen(),
    ),
  );
}
