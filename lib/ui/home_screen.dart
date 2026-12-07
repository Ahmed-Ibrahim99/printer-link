import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../data/app_store.dart';
import '../print/print_source.dart';
import '../printer/printer_controller.dart';
import 'add_printer_screen.dart';
import 'note_screen.dart';
import 'preview_screen.dart';
import 'printer_screen.dart';
import 'printers_screen.dart';
import 'scan_screen.dart';
import 'theme.dart';
import 'widgets.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _opening = false;

  String get _greeting {
    final h = DateTime.now().hour;
    if (h < 5) return 'Good night';
    if (h < 12) return 'Good morning';
    if (h < 18) return 'Good afternoon';
    return 'Good evening';
  }

  Future<void> _open(Future<PrintSource?> Function() loader) async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      final src = await loader();
      if (src == null || !mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => PreviewScreen(source: src)));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not open the file: $e')));
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<PrintSource?> _pickPhotos() async {
    final files = await ImagePicker().pickMultiImage(requestFullMetadata: false);
    if (files.isEmpty) return null;
    return ImageFileSource.open(files.map((f) => File(f.path)).toList());
  }

  Future<PrintSource?> _pickPdf() async {
    final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
    if (files.isEmpty) return null;
    final path = files.first.path;
    if (path == null) return null;
    return PdfSource.open(path, title: files.first.name);
  }

  Future<PrintSource?> _scan() async {
    final f = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 95, requestFullMetadata: false);
    if (f == null) return null;
    return ImageFileSource.open([File(f.path)], kind: SourceKind.scan, title: 'Scanned page');
  }

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    return Scaffold(
      body: SafeArea(
        child: Stack(
          children: [
            RefreshIndicator(
              onRefresh: scope.printer.refresh,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('$_greeting 👋', style: AppText.label.copyWith(color: AppColors.ink2)),
                            Text('PrintLink', style: AppText.display),
                          ],
                        ),
                      ),
                      _HeaderButton(
                        label: AppColors.isDark ? 'Switch to light mode' : 'Switch to dark mode',
                        icon: AppColors.isDark ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
                        onTap: () =>
                            scope.store.setAppearance(AppColors.isDark ? AppearanceMode.light : AppearanceMode.dark),
                      ),
                      const SizedBox(width: 10),
                      _HeaderButton(
                        label: 'Settings',
                        icon: Icons.tune_rounded,
                        onTap: () =>
                            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PrinterScreen())),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  ListenableBuilder(
                    listenable: Listenable.merge([scope.printer, scope.store]),
                    builder: (context, _) => PrinterCard(printer: scope.printer, store: scope.store),
                  ),
                  const SizedBox(height: 24),
                  Text('What would you like to print?', style: AppText.headline),
                  const SizedBox(height: 12),
                  GridView.count(
                    crossAxisCount: 2,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    childAspectRatio: 1.12,
                    children: [
                      ActionTile(
                        icon: Icons.photo_outlined,
                        title: 'Photos',
                        subtitle: 'JPG · PNG · WebP',
                        onTap: () => _open(_pickPhotos),
                      ),
                      ActionTile(
                        icon: Icons.description_outlined,
                        title: 'Documents',
                        subtitle: 'PDF files',
                        onTap: () => _open(_pickPdf),
                      ),
                      ActionTile(
                        icon: Icons.edit_outlined,
                        title: 'Quick note',
                        subtitle: 'Type & print text',
                        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NoteScreen())),
                      ),
                      ListenableBuilder(
                        listenable: scope.printer,
                        builder: (context, _) => scope.printer.canScan
                            ? ActionTile(
                                icon: Icons.document_scanner_outlined,
                                title: 'Scan',
                                subtitle: 'Printer’s scanner',
                                onTap: () =>
                                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ScanScreen())),
                              )
                            : ActionTile(
                                icon: Icons.photo_camera_outlined,
                                title: 'Scan & print',
                                subtitle: 'Use your camera',
                                onTap: () => _open(_scan),
                              ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  ListenableBuilder(
                    listenable: scope.store,
                    builder: (context, _) => _Recent(store: scope.store),
                  ),
                ],
              ),
            ),
            if (_opening)
              Positioned.fill(
                child: ColoredBox(
                  color: AppColors.bg.withValues(alpha: 0.4),
                  child: const Center(child: CircularProgressIndicator()),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _HeaderButton extends StatelessWidget {
  const _HeaderButton({required this.label, required this.icon, required this.onTap});
  final String label;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    child: Material(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: AppColors.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: SizedBox(
          width: 44,
          height: 44,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 250),
            transitionBuilder: (c, a) => RotationTransition(turns: Tween(begin: 0.75, end: 1.0).animate(a), child: c),
            child: Icon(icon, key: ValueKey(icon), color: AppColors.ink),
          ),
        ),
      ),
    ),
  );
}

/// Gradient hero card showing the printer state (Figma "Printer Card").
class PrinterCard extends StatelessWidget {
  const PrinterCard({super.key, required this.printer, required this.store});

  final PrinterController printer;
  final AppStore store;

  @override
  Widget build(BuildContext context) {
    final connected = printer.isConnected;
    final (tone, chip) = printerChip(printer);
    final white70 = Colors.white.withValues(alpha: 0.75);
    return Semantics(
      button: true,
      label: 'Printer status: $chip',
      child: GestureDetector(
        onTap: () {
          if (printer.state == ConnState.needsPermission) {
            printer.connect();
          } else if (connected) {
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PrinterScreen()));
          } else if (printer.isNetwork || store.savedPrinters.isNotEmpty) {
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PrintersScreen()));
          } else {
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AddPrinterScreen()));
          }
        },
        child: Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            gradient: AppColors.heroGradient,
            borderRadius: BorderRadius.circular(24),
            boxShadow: [
              BoxShadow(
                color: AppColors.primary.withValues(alpha: 0.30),
                blurRadius: 30,
                offset: const Offset(0, 14),
                spreadRadius: -10,
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Icon(
                      printer.isNetwork
                          ? Icons.wifi_rounded
                          : connected
                          ? Icons.print_rounded
                          : Icons.usb_rounded,
                      color: Colors.white,
                      size: 26,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          connected || (printer.isNetwork && printer.network != null)
                              ? printer.displayName
                              : printer.state == ConnState.needsPermission && printer.device != null
                              ? printer.device!.label
                              : (store.lastPrinterName ?? 'No printer connected'),
                          style: AppText.headline.copyWith(color: Colors.white),
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 3),
                        Text(
                          connected
                              ? '${printer.linkName} · ${printer.driver.name}'
                              : printer.isNetwork && printer.network != null
                              ? 'Wi‑Fi · ${printer.network!.host}'
                              : printer.state == ConnState.needsPermission
                              ? 'Printer found — allow USB access'
                              : store.lastPrinterName != null
                              ? 'Last used · not connected'
                              : 'Plug in a USB printer or add a Wi‑Fi printer',
                          style: AppText.caption.copyWith(color: white70),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right_rounded, color: white70),
                ],
              ),
              const SizedBox(height: 18),
              StatusChip(tone: tone, label: chip),
              const SizedBox(height: 18),
              Row(
                children: [
                  _Stat(label: 'Paper', value: store.paper.label),
                  const SizedBox(width: 8),
                  _Stat(label: 'Today', value: '${store.printedToday} ${store.printedToday == 1 ? 'page' : 'pages'}'),
                  const SizedBox(width: 8),
                  _Stat(
                    label: 'Print in',
                    value: (connected ? printer.supportsColor && store.color : store.color) ? 'Colour' : 'B&W',
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(14)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: AppText.caption.copyWith(color: Colors.white.withValues(alpha: 0.75)),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          Text(
            value,
            style: AppText.label.copyWith(color: Colors.white),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    ),
  );
}

class _Recent extends StatelessWidget {
  const _Recent({required this.store});
  final AppStore store;

  static IconData iconFor(SourceKind k) => switch (k) {
    SourceKind.photo => Icons.photo_outlined,
    SourceKind.pdf => Icons.description_outlined,
    SourceKind.note => Icons.edit_outlined,
    SourceKind.scan => Icons.document_scanner_outlined,
    SourceKind.test => Icons.print_outlined,
  };

  static String ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'Just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 24) return '${d.inHours} h ago';
    if (d.inDays == 1) return 'Yesterday';
    return '${d.inDays} days ago';
  }

  @override
  Widget build(BuildContext context) {
    final items = store.recent.take(5).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text('Recent jobs', style: AppText.headline)),
            if (items.isNotEmpty)
              TextButton(
                onPressed: store.clearRecent,
                child: Text('Clear', style: AppText.label.copyWith(color: AppColors.primary)),
              ),
          ],
        ),
        const SizedBox(height: 8),
        AppCard(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: items.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 18),
                  child: Row(
                    children: [
                      IconBox(Icons.history_rounded, size: 40, radius: 12, bg: AppColors.bg, fg: AppColors.ink3),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Your printed documents will show up here.',
                          style: AppText.body.copyWith(color: AppColors.ink2),
                        ),
                      ),
                    ],
                  ),
                )
              : Column(
                  children: [
                    for (var i = 0; i < items.length; i++)
                      DecoratedBox(
                        decoration: BoxDecoration(
                          border: i < items.length - 1 ? Border(bottom: BorderSide(color: AppColors.border)) : null,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Row(
                            children: [
                              IconBox(iconFor(items[i].kind), size: 40, radius: 12),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      items[i].title,
                                      style: AppText.bodyStrong,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    Text(
                                      '${items[i].pages} ${items[i].pages == 1 ? 'page' : 'pages'} · ${ago(items[i].time)}',
                                      style: AppText.caption.copyWith(color: AppColors.ink2),
                                    ),
                                  ],
                                ),
                              ),
                              items[i].ok
                                  ? IconBox(
                                      Icons.check_rounded,
                                      size: 28,
                                      radius: 999,
                                      bg: AppColors.successBg,
                                      fg: AppColors.success,
                                    )
                                  : IconBox(
                                      Icons.close_rounded,
                                      size: 28,
                                      radius: 999,
                                      bg: AppColors.dangerBg,
                                      fg: AppColors.danger,
                                    ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}
