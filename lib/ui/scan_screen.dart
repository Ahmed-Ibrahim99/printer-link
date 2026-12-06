import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../app_scope.dart';
import '../print/print_source.dart';
import '../scan/pixma_scanner.dart';
import 'preview_screen.dart';
import 'theme.dart';
import 'widgets.dart';

enum ScanArea { a4, letter }

/// Scans from the connected Canon PIXMA scanner, then prints, saves or
/// shares the result.
class ScanScreen extends StatefulWidget {
  const ScanScreen({super.key});

  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<ScanScreen> {
  bool _color = false;
  int _dpi = 300;
  ScanArea _area = ScanArea.a4;
  PixmaScanner? _scanner;
  double _progress = 0;
  String _stage = '';
  String? _error;
  File? _result;
  bool get _busy => _scanner != null;

  Future<void> _scan() async {
    final p = AppScope.of(context).printer;
    final dev = p.device;
    if (dev == null || !p.canScan) {
      setState(() => _error = 'Connect a Canon PIXMA scanner/printer first.');
      return;
    }
    final scanner = PixmaScanner(p.api, dev.name);
    setState(() {
      _scanner = scanner;
      _error = null;
      _result = null;
      _progress = 0;
      _stage = 'Starting';
    });
    try {
      final image = await p.runJob(() => scanner.scan(
            dpi: _dpi,
            color: _color,
            widthIn: _area == ScanArea.a4 ? 210 / 25.4 : 8.5,
            heightIn: _area == ScanArea.a4 ? 297 / 25.4 : 11.0,
            onProgress: (f, s) {
              if (mounted) {
                setState(() {
                  _progress = f;
                  _stage = s;
                });
              }
            },
          ));
      setState(() => _stage = 'Saving');
      final jpg = await Isolate.run(() => _toJpeg(image));
      final dir = await getApplicationDocumentsDirectory();
      final f = File('${dir.path}/scans/scan_${DateTime.now().millisecondsSinceEpoch}.jpg');
      await f.parent.create(recursive: true);
      await f.writeAsBytes(jpg);
      HapticFeedback.mediumImpact();
      if (mounted) setState(() => _result = f);
    } on ScanCancelled {
      if (mounted) setState(() => _error = 'Scan cancelled');
    } catch (e) {
      if (mounted) setState(() => _error = e is StateError ? e.message : e.toString());
    } finally {
      if (mounted) setState(() => _scanner = null);
    }
  }

  static Uint8List _toJpeg(ScanImage s) {
    final im = img.Image(width: s.width, height: s.height, numChannels: s.color ? 3 : 1);
    final px = s.pixels;
    if (s.color) {
      for (var y = 0, i = 0; y < s.height; y++) {
        for (var x = 0; x < s.width; x++, i += 3) {
          im.setPixelRgb(x, y, px[i], px[i + 1], px[i + 2]);
        }
      }
    } else {
      for (var y = 0, i = 0; y < s.height; y++) {
        for (var x = 0; x < s.width; x++, i++) {
          im.setPixelRgb(x, y, px[i], px[i], px[i]);
        }
      }
    }
    return img.encodeJpg(im, quality: 88);
  }

  Future<void> _save() async {
    final f = _result;
    if (f == null) return;
    try {
      final where = await const MethodChannel('laserlink/share').invokeMethod<String>('saveToDownloads', {
        'path': f.path,
        'name': 'LaserLink_${DateTime.now().toIso8601String().substring(0, 19).replaceAll(':', '-')}.jpg',
        'mime': 'image/jpeg',
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Saved to $where')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save: $e')));
    }
  }

  Future<void> _share() async {
    final f = _result;
    if (f == null) return;
    await SharePlus.instance.share(ShareParams(files: [XFile(f.path, mimeType: 'image/jpeg')], text: 'Scanned with LaserLink'));
  }

  Future<void> _print() async {
    final f = _result;
    if (f == null) return;
    final src = await ImageFileSource.open([f], kind: SourceKind.scan, title: 'Scanned page');
    if (!mounted) return;
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PreviewScreen(source: src)));
  }

  @override
  Widget build(BuildContext context) {
    final p = AppScope.of(context).printer;
    return PopScope(
      canPop: !_busy,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _scanner?.cancel();
      },
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(children: [
            TopBar(title: 'Scan', trailing: _busy ? Pill('Cancel', color: AppColors.danger, onTap: () => _scanner?.cancel()) : null),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                children: [
                  Container(
                    height: 320,
                    decoration: BoxDecoration(color: AppColors.tint, borderRadius: BorderRadius.circular(24)),
                    alignment: Alignment.center,
                    child: _result != null
                        ? Padding(
                            padding: const EdgeInsets.all(16),
                            child: Container(
                              decoration: BoxDecoration(
                                  boxShadow: [BoxShadow(color: AppColors.shadow, blurRadius: 16, offset: const Offset(0, 6))]),
                              child: Image.file(_result!, fit: BoxFit.contain),
                            ),
                          )
                        : _busy
                            ? Padding(
                                padding: const EdgeInsets.all(28),
                                child: Column(mainAxisSize: MainAxisSize.min, children: [
                                  SizedBox(
                                    width: 120,
                                    height: 120,
                                    child: CircularProgressIndicator(
                                        value: _progress > 0.05 ? _progress : null,
                                        strokeWidth: 10,
                                        backgroundColor: AppColors.surface),
                                  ),
                                  const SizedBox(height: 18),
                                  Text(_stage, style: AppText.headline),
                                  Text('${(_progress * 100).round()}%', style: AppText.label.copyWith(color: AppColors.ink2)),
                                ]),
                              )
                            : Column(mainAxisSize: MainAxisSize.min, children: [
                                IconBox(Icons.document_scanner_outlined, size: 72, radius: 22, bg: AppColors.surface),
                                const SizedBox(height: 14),
                                Text('Place the page face down', style: AppText.headline),
                                const SizedBox(height: 4),
                                Text('Top-left corner of the glass, then tap Scan',
                                    style: AppText.caption.copyWith(color: AppColors.ink2)),
                              ]),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(color: AppColors.dangerBg, borderRadius: BorderRadius.circular(16)),
                      child: Row(children: [
                        Icon(Icons.error_outline_rounded, color: AppColors.danger),
                        const SizedBox(width: 10),
                        Expanded(child: Text(_error!, style: AppText.body.copyWith(color: AppColors.ink))),
                      ]),
                    ),
                  ],
                  if (_result != null) ...[
                    const SizedBox(height: 16),
                    Row(children: [
                      Expanded(child: LlButton(label: 'Print', icon: Icons.print_rounded, onPressed: _print)),
                      const SizedBox(width: 10),
                      Expanded(child: LlButton(label: 'Save', icon: Icons.download_rounded, primary: false, onPressed: _save)),
                      const SizedBox(width: 10),
                      Expanded(child: LlButton(label: 'Share', icon: Icons.ios_share_rounded, primary: false, onPressed: _share)),
                    ]),
                  ],
                  const SizedBox(height: 16),
                  AppCard(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                    child: Column(children: [
                      SettingRow(
                        icon: Icons.palette_outlined,
                        title: 'Colour',
                        subtitle: _color ? 'Full colour' : 'Greyscale (smaller, faster)',
                        trailing: Segmented<bool>(
                          options: const {false: 'Grey', true: 'Colour'},
                          value: _color,
                          onChanged: _busy ? (_) {} : (v) => setState(() => _color = v),
                        ),
                      ),
                      SettingRow(
                        icon: Icons.high_quality_outlined,
                        title: 'Resolution',
                        subtitle: _dpi >= 600 ? 'Best detail, slow' : (_dpi == 300 ? 'Documents & photos' : 'Fast preview'),
                        stacked: true,
                        trailing: Segmented<int>(
                          options: const {150: '150 dpi', 300: '300 dpi', 600: '600 dpi'},
                          value: _dpi,
                          onChanged: _busy ? (_) {} : (v) => setState(() => _dpi = v),
                        ),
                      ),
                      SettingRow(
                        icon: Icons.crop_portrait_rounded,
                        title: 'Scan area',
                        divider: false,
                        trailing: Segmented<ScanArea>(
                          options: const {ScanArea.a4: 'A4', ScanArea.letter: 'Letter'},
                          value: _area,
                          onChanged: _busy ? (_) {} : (v) => setState(() => _area = v),
                        ),
                      ),
                    ]),
                  ),
                  const SizedBox(height: 12),
                  Text('Scanner: ${p.displayName}', textAlign: TextAlign.center,
                      style: AppText.caption.copyWith(color: AppColors.ink2)),
                ],
              ),
            ),
            BottomBar(
              child: LlButton(
                label: _busy ? 'Scanning…' : (_result != null ? 'Scan again' : 'Scan'),
                icon: Icons.document_scanner_rounded,
                loading: _busy,
                onPressed: p.canScan && !_busy ? _scan : null,
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
