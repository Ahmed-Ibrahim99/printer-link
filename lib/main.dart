import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_scope.dart';
import 'data/app_store.dart';
import 'print/print_source.dart';
import 'printer/fake_usb_printer.dart';
import 'printer/printer_controller.dart';
import 'printer/usb_printer.dart';
import 'ui/home_screen.dart';
import 'ui/preview_screen.dart';
import 'ui/theme.dart';

/// Build with `--dart-define=LASERLINK_FAKE_PRINTER=true` to use a simulated
/// P1102 (for emulators); jobs are then saved to the app's documents folder.
const bool kFakePrinter = bool.fromEnvironment('LASERLINK_FAKE_PRINTER');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.dark,
    systemNavigationBarColor: Colors.white,
    systemNavigationBarIconBrightness: Brightness.dark,
  ));
  final store = await AppStore.open();
  final UsbPrinterApi api = kFakePrinter ? FakeUsbPrinterApi() : ChannelUsbPrinterApi();
  final printer = PrinterController(api);
  runApp(LaserLinkApp(printer: printer, store: store));
  printer.start();
}

class LaserLinkApp extends StatefulWidget {
  const LaserLinkApp({super.key, required this.printer, required this.store, this.googleFonts = true});

  final PrinterController printer;
  final AppStore store;
  final bool googleFonts;

  @override
  State<LaserLinkApp> createState() => _LaserLinkAppState();
}

class _LaserLinkAppState extends State<LaserLinkApp> {
  final _nav = GlobalKey<NavigatorState>();
  static const _share = MethodChannel('laserlink/share');
  late final ThemeData _theme = buildTheme(googleFonts: widget.googleFonts);

  @override
  void initState() {
    super.initState();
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
        src = await ImageFileSource.open(images.map((f) => File(f['path'] as String)).toList(),
            title: files.length == 1 ? first['name'] as String? : null);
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
          title: 'LaserLink',
          debugShowCheckedModeBanner: false,
          theme: _theme,
          home: const HomeScreen(),
        ),
      );
}
