import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../app_scope.dart';
import '../net/http_transport.dart';
import '../print/print_source.dart';
import '../printer/printer_controller.dart';
import '../scan/escl_scanner.dart';
import '../scan/pixma_scanner.dart';
import 'preview_screen.dart';
import 'theme.dart';
import 'widgets.dart';

enum ScanArea { a4, letter }

/// Scans from the connected scanner (Canon PIXMA over USB, or any eSCL /
/// AirScan scanner over Wi-Fi or IPP-USB), then prints, saves or shares it.
class ScanScreen extends StatefulWidget {
  const ScanScreen({super.key});

  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<ScanScreen> {
  bool _color = false;
  int _dpi = 300;
  ScanArea _area = ScanArea.a4;
  ScanSource _source = ScanSource.glass;
  bool _duplex = false;
  PixmaScanner? _scanner;
  EsclScanner? _escl;
  EsclCapabilities? _caps;
  double _progress = 0;
  String _stage = '';
  String? _error;
  List<File> _results = [];
  bool _loadingCaps = false;
  bool get _busy => _scanner != null || _escl != null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final p = AppScope.of(context).printer;
    if (p.escl != null && _caps == null && !_loadingCaps) _loadCaps(p);
  }

  Future<void> _loadCaps(PrinterController p) async {
    _loadingCaps = true;
    try {
      final caps = await p.escl!.scanner().capabilities();
      if (!mounted) return;
      setState(() {
        _caps = caps;
        if (!caps.hasPlaten && caps.hasFeeder) _source = ScanSource.feeder;
        if (!caps.color) _color = false;
      });
    } catch (e) {
      if (mounted) {
        setState(
          () => _error =
              'Could not read the scanner’s settings: ${e is ScanException || e is NetworkUnreachable ? e.toString() : e}',
        );
      }
    } finally {
      _loadingCaps = false;
    }
  }

  void _onProgress(double f, String s) {
    if (mounted) {
      setState(() {
        _progress = f;
        _stage = s;
      });
    }
  }

  Future<void> _scan() async {
    final p = AppScope.of(context).printer;
    if (!p.canScan) {
      setState(() => _error = 'Connect a printer with a scanner first.');
      return;
    }
    final widthIn = _area == ScanArea.a4 ? 210 / 25.4 : 8.5;
    final heightIn = _area == ScanArea.a4 ? 297 / 25.4 : 11.0;
    setState(() {
      _error = null;
      _results = [];
      _progress = 0;
      _stage = 'Starting';
    });
    final dir = await getApplicationDocumentsDirectory();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    Future<File> save(Uint8List jpg, int i) async {
      final f = File('${dir.path}/scans/scan_${stamp}_${i + 1}.jpg');
      await f.parent.create(recursive: true);
      await f.writeAsBytes(jpg);
      return f;
    }

    try {
      final files = <File>[];
      if (p.escl != null) {
        final sc = p.escl!.scanner();
        setState(() => _escl = sc);
        final caps = _caps ?? await sc.capabilities();
        _caps ??= caps;
        final pages = await p.runJob(
          () => sc.scan(
            caps: caps,
            source: _source,
            duplex: _duplex,
            color: _color,
            dpi: _dpi,
            widthIn: widthIn,
            heightIn: heightIn,
            onProgress: _onProgress,
          ),
        );
        for (var i = 0; i < pages.length; i++) {
          files.add(await save(pages[i], i));
        }
      } else {
        final dev = p.device!;
        final scanner = PixmaScanner(p.api, dev.name);
        setState(() => _scanner = scanner);
        final image = await p.runJob(
          () => scanner.scan(dpi: _dpi, color: _color, widthIn: widthIn, heightIn: heightIn, onProgress: _onProgress),
        );
        setState(() => _stage = 'Saving');
        final jpg = await Isolate.run(() => _toJpeg(image));
        files.add(await save(jpg, 0));
      }
      unawaited(HapticFeedback.mediumImpact());
      if (mounted) setState(() => _results = files);
    } on ScanCancelled {
      if (mounted) setState(() => _error = 'Scan cancelled');
    } catch (e) {
      if (mounted) {
        setState(
          () => _error = e is StateError
              ? e.message
              : e is NetworkUnreachable
              ? '${e.message}. Check that the scanner is on and on the same Wi‑Fi.'
              : e.toString(),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _scanner = null;
          _escl = null;
        });
      }
    }
  }

  void _cancel() {
    _scanner?.cancel();
    _escl?.cancel();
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

  String get _stamp => DateTime.now().toIso8601String().substring(0, 19).replaceAll(':', '-');

  Future<void> _save() async {
    if (_results.isEmpty) return;
    try {
      String? where;
      for (var i = 0; i < _results.length; i++) {
        where = await const MethodChannel('printlink/share').invokeMethod<String>('saveToDownloads', {
          'path': _results[i].path,
          'name': 'PrintLink_$_stamp${_results.length > 1 ? '_${i + 1}' : ''}.jpg',
          'mime': 'image/jpeg',
        });
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_results.length > 1 ? '${_results.length} pages saved to $where' : 'Saved to $where')),
        );
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save: $e')));
    }
  }

  Future<void> _share() async {
    if (_results.isEmpty) return;
    await SharePlus.instance.share(
      ShareParams(
        files: [for (final f in _results) XFile(f.path, mimeType: 'image/jpeg')],
        text: 'Scanned with PrintLink',
      ),
    );
  }

  Future<void> _print() async {
    if (_results.isEmpty) return;
    final src = await ImageFileSource.open(
      _results,
      kind: SourceKind.scan,
      title: _results.length > 1 ? 'Scanned pages' : 'Scanned page',
    );
    if (!mounted) return;
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PreviewScreen(source: src)));
  }

  @override
  Widget build(BuildContext context) {
    final p = AppScope.of(context).printer;
    final caps = _caps;
    final feeder = caps?.hasFeeder ?? false;
    final dpis = caps == null
        ? const [150, 300, 600]
        : [
            for (final d in const [150, 300, 600])
              if (caps.resolutions.any((r) => r >= d)) d,
          ];
    if (!dpis.contains(_dpi) && dpis.isNotEmpty) _dpi = dpis.last;
    return PopScope(
      canPop: !_busy,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _cancel();
      },
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              TopBar(
                title: 'Scan',
                trailing: _busy ? Pill('Cancel', color: AppColors.danger, onTap: _cancel) : null,
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                  children: [
                    Container(
                      height: 320,
                      decoration: BoxDecoration(color: AppColors.tint, borderRadius: BorderRadius.circular(24)),
                      alignment: Alignment.center,
                      child: _results.isNotEmpty
                          ? Stack(
                              children: [
                                Positioned.fill(
                                  child: Padding(
                                    padding: const EdgeInsets.all(16),
                                    child: Container(
                                      decoration: BoxDecoration(
                                        boxShadow: [
                                          BoxShadow(
                                            color: AppColors.shadow,
                                            blurRadius: 16,
                                            offset: const Offset(0, 6),
                                          ),
                                        ],
                                      ),
                                      child: Image.file(_results.first, fit: BoxFit.contain),
                                    ),
                                  ),
                                ),
                                if (_results.length > 1)
                                  Positioned(
                                    right: 14,
                                    top: 14,
                                    child: Pill('${_results.length} pages', color: AppColors.primary),
                                  ),
                              ],
                            )
                          : _busy
                          ? Padding(
                              padding: const EdgeInsets.all(28),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SizedBox(
                                    width: 120,
                                    height: 120,
                                    child: CircularProgressIndicator(
                                      value: _progress > 0.05 ? _progress : null,
                                      strokeWidth: 10,
                                      backgroundColor: AppColors.surface,
                                    ),
                                  ),
                                  const SizedBox(height: 18),
                                  Text(_stage, style: AppText.headline),
                                  Text(
                                    '${(_progress * 100).round()}%',
                                    style: AppText.label.copyWith(color: AppColors.ink2),
                                  ),
                                ],
                              ),
                            )
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconBox(
                                  _source == ScanSource.feeder
                                      ? Icons.layers_outlined
                                      : Icons.document_scanner_outlined,
                                  size: 72,
                                  radius: 22,
                                  bg: AppColors.surface,
                                ),
                                const SizedBox(height: 14),
                                Text(
                                  _source == ScanSource.feeder
                                      ? 'Load pages in the feeder'
                                      : 'Place the page face down',
                                  style: AppText.headline,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _source == ScanSource.feeder
                                      ? 'Face up, top edge first, then tap Scan'
                                      : 'Top-left corner of the glass, then tap Scan',
                                  style: AppText.caption.copyWith(color: AppColors.ink2),
                                ),
                              ],
                            ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(color: AppColors.dangerBg, borderRadius: BorderRadius.circular(16)),
                        child: Row(
                          children: [
                            Icon(Icons.error_outline_rounded, color: AppColors.danger),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(_error!, style: AppText.body.copyWith(color: AppColors.ink)),
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (_results.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: LlButton(label: 'Print', icon: Icons.print_rounded, onPressed: _print),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: LlButton(
                              label: 'Save',
                              icon: Icons.download_rounded,
                              primary: false,
                              onPressed: _save,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: LlButton(
                              label: 'Share',
                              icon: Icons.ios_share_rounded,
                              primary: false,
                              onPressed: _share,
                            ),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 16),
                    AppCard(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                      child: Column(
                        children: [
                          if (feeder)
                            SettingRow(
                              icon: Icons.input_rounded,
                              title: 'Source',
                              subtitle: _source == ScanSource.feeder
                                  ? 'Document feeder, several pages'
                                  : 'Scanner glass',
                              trailing: Segmented<ScanSource>(
                                options: {if (caps!.hasPlaten) ScanSource.glass: 'Glass', ScanSource.feeder: 'Feeder'},
                                value: _source,
                                onChanged: _busy ? (_) {} : (v) => setState(() => _source = v),
                              ),
                            ),
                          if (feeder && caps!.feederDuplex && _source == ScanSource.feeder)
                            SettingRow(
                              icon: Icons.flip_rounded,
                              title: 'Sides',
                              trailing: Segmented<bool>(
                                options: const {false: '1‑sided', true: '2‑sided'},
                                value: _duplex,
                                onChanged: _busy ? (_) {} : (v) => setState(() => _duplex = v),
                              ),
                            ),
                          if (caps == null || caps.color)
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
                            subtitle: _dpi >= 600
                                ? 'Best detail, slow'
                                : (_dpi == 300 ? 'Documents & photos' : 'Fast preview'),
                            stacked: true,
                            trailing: Segmented<int>(
                              options: {for (final d in dpis) d: '$d dpi'},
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
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Scanner: ${caps?.makeModel ?? p.displayName}'
                      '${p.escl != null ? ' · ${p.isNetwork ? 'Wi‑Fi' : 'USB'} (eSCL)' : ''}',
                      textAlign: TextAlign.center,
                      style: AppText.caption.copyWith(color: AppColors.ink2),
                    ),
                  ],
                ),
              ),
              BottomBar(
                child: LlButton(
                  label: _busy ? 'Scanning…' : (_results.isNotEmpty ? 'Scan again' : 'Scan'),
                  icon: Icons.document_scanner_rounded,
                  loading: _busy,
                  onPressed: p.canScan && !_busy ? _scan : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
