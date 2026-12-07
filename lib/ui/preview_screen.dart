import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../print/page_composer.dart';
import '../print/print_job.dart';
import '../print/print_settings.dart';
import '../print/print_source.dart';
import '../printer/mono_bitmap.dart';
import '../printer/zjs_writer.dart';
import 'connect_screen.dart';
import 'printing_screen.dart';
import 'theme.dart';
import 'widgets.dart';

class PreviewScreen extends StatefulWidget {
  const PreviewScreen({super.key, required this.source, this.ownsSource = true});

  final PrintSource source;
  final bool ownsSource;

  @override
  State<PreviewScreen> createState() => _PreviewScreenState();
}

class _PreviewScreenState extends State<PreviewScreen> {
  late PrintSettings _s;
  bool _init = false;
  int _page = 0;
  final _cache = <String, Future<ui.Image>>{};
  final _rangeCtrl = TextEditingController();
  String? _rangeError;
  final _pager = PageController(viewportFraction: 0.72);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_init) return;
    _init = true;
    final store = AppScope.of(context).store;
    final src = widget.source;
    _s = PrintSettings(
      paper: store.paper,
      tonerSave: store.tonerSave,
      density: store.density,
      halftone: src.defaultHalftone,
      autoLevels: src.kind == SourceKind.scan,
      fit: FitMode.fit,
      color: store.color,
    );
    src.prepare(_s);
  }

  @override
  void dispose() {
    for (final f in _cache.values) {
      f.then((img) => img.dispose(), onError: (_) {});
    }
    _rangeCtrl.dispose();
    _pager.dispose();
    if (widget.ownsSource) widget.source.dispose();
    super.dispose();
  }

  void _update(PrintSettings s) {
    setState(() {
      final layoutChanged = s.paper != _s.paper || s.fit != _s.fit || s.orientation != _s.orientation;
      _s = s;
      if (layoutChanged) {
        widget.source.prepare(_s);
        if (_page >= widget.source.pageCount) _page = 0;
      }
    });
  }

  String _key(int i) => '$i|${_s.paper.name}|${_s.fit.name}|${_s.orientation.name}';

  Future<ui.Image> _preview(int i) =>
      _cache.putIfAbsent(_key(i), () => const PageComposer().render(widget.source, i, _s, 48));

  int get _pagesToPrint => _s.selectedPages(widget.source.pageCount).length * _s.copies;

  void _print() {
    final scope = AppScope.of(context);
    if (!scope.printer.isReady) {
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ConnectScreen()));
      return;
    }
    final job = PrintJob(source: widget.source, settings: _s, printer: scope.printer);
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PrintingScreen(job: job)));
  }

  @override
  Widget build(BuildContext context) {
    final src = widget.source;
    final count = src.pageCount;
    final printer = AppScope.of(context).printer;
    final aspect = _s.paper.aspect;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            TopBar(title: 'Print preview', trailing: Pill('$count ${count == 1 ? 'page' : 'pages'}')),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                children: [
                  Container(
                    height: 300,
                    decoration: BoxDecoration(color: AppColors.tint, borderRadius: BorderRadius.circular(24)),
                    child: PageView.builder(
                      controller: _pager,
                      itemCount: count,
                      onPageChanged: (i) => setState(() => _page = i),
                      itemBuilder: (context, i) => AnimatedScale(
                        duration: const Duration(milliseconds: 200),
                        scale: i == _page ? 1 : 0.86,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 18),
                            child: AspectRatio(
                              aspectRatio: aspect,
                              child: _PagePreview(
                                key: ValueKey(_key(i)),
                                image: _preview(i),
                                dimmed: !_s.selectedPages(count).contains(i),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  _Dots(count: count, index: _page),
                  const SizedBox(height: 16),
                  Text(
                    src.title,
                    style: AppText.bodyStrong.copyWith(color: AppColors.ink2),
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 12),
                  AppCard(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                    child: Column(
                      children: [
                        SettingRow(
                          icon: Icons.copy_rounded,
                          title: 'Copies',
                          subtitle: 'How many sets',
                          trailing: LlStepper(
                            value: _s.copies,
                            onChanged: (v) => _update(_s.copyWith(copies: v)),
                          ),
                        ),
                        SettingRow(
                          icon: Icons.crop_portrait_rounded,
                          title: 'Paper size',
                          subtitle: 'Loaded in tray',
                          stacked: true,
                          trailing: Segmented<PaperSize>(
                            options: const {PaperSize.a4: 'A4', PaperSize.letter: 'Letter', PaperSize.legal: 'Legal'},
                            value: _s.paper,
                            onChanged: (v) => _update(_s.copyWith(paper: v)),
                          ),
                        ),
                        if (src.contentSize(0) != null)
                          SettingRow(
                            icon: Icons.fit_screen_rounded,
                            title: 'Fit to page',
                            subtitle: _s.fit == FitMode.fit ? 'Whole page, with margins' : 'Fill paper, may crop',
                            trailing: Segmented<FitMode>(
                              options: const {FitMode.fit: 'Fit', FitMode.fill: 'Fill'},
                              value: _s.fit,
                              onChanged: (v) => _update(_s.copyWith(fit: v)),
                            ),
                          ),
                        SettingRow(
                          icon: Icons.screen_rotation_alt_rounded,
                          title: 'Orientation',
                          stacked: true,
                          trailing: Segmented<PageOrientation>(
                            options: const {
                              PageOrientation.auto: 'Auto',
                              PageOrientation.portrait: 'Port.',
                              PageOrientation.landscape: 'Land.',
                            },
                            value: _s.orientation,
                            onChanged: (v) => _update(_s.copyWith(orientation: v)),
                          ),
                        ),
                        if (printer.supportsColor)
                          SettingRow(
                            icon: Icons.palette_outlined,
                            title: 'Colour',
                            subtitle: _s.color ? 'Full colour' : 'Black ink only',
                            trailing: Segmented<bool>(
                              options: const {true: 'Colour', false: 'B&W'},
                              value: _s.color,
                              onChanged: (v) {
                                _update(_s.copyWith(color: v));
                                AppScope.of(context).store.setColor(v);
                              },
                            ),
                          ),
                        if (printer.supportsDuplex)
                          SettingRow(
                            icon: Icons.flip_rounded,
                            title: 'Sides',
                            subtitle: _s.duplex ? 'Both sides (long edge)' : 'One side',
                            trailing: Segmented<bool>(
                              options: const {false: '1‑sided', true: '2‑sided'},
                              value: _s.duplex,
                              onChanged: (v) => _update(_s.copyWith(duplex: v)),
                            ),
                          ),
                        SettingRow(
                          icon: Icons.texture_rounded,
                          title: 'Optimise for',
                          subtitle: _s.halftone == HalftoneMode.photo ? 'Smooth shades' : 'Sharp text & lines',
                          trailing: Segmented<HalftoneMode>(
                            options: const {HalftoneMode.document: 'Text', HalftoneMode.photo: 'Photo'},
                            value: _s.halftone,
                            onChanged: (v) => _update(_s.copyWith(halftone: v)),
                          ),
                        ),
                        SettingRow(
                          icon: Icons.contrast_rounded,
                          title: 'Darkness',
                          stacked: true,
                          trailing: Segmented<int>(
                            options: const {2: 'Light', 3: 'Normal', 4: 'Dark'},
                            value: _s.density.clamp(2, 4),
                            onChanged: (v) => _update(_s.copyWith(density: v)),
                          ),
                        ),
                        if (src.kind == SourceKind.scan)
                          SettingRow(
                            icon: Icons.auto_fix_high_rounded,
                            title: 'Clean background',
                            subtitle: 'Whiten paper in photos of documents',
                            trailing: Switch(
                              value: _s.autoLevels,
                              onChanged: (v) => _update(_s.copyWith(autoLevels: v)),
                            ),
                          ),
                        if (count > 1)
                          SettingRow(
                            icon: Icons.filter_none_rounded,
                            title: 'Pages',
                            subtitle: _rangeError ?? (_s.pages == null ? 'All $count pages' : 'e.g. 1-3, 5'),
                            trailing: SizedBox(
                              width: 110,
                              child: TextField(
                                controller: _rangeCtrl,
                                keyboardType: TextInputType.datetime,
                                textAlign: TextAlign.center,
                                style: AppText.label,
                                decoration: const InputDecoration(
                                  isDense: true,
                                  hintText: 'All',
                                  contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                                ),
                                onChanged: (t) {
                                  try {
                                    final r = parsePageRange(t, count);
                                    setState(() => _rangeError = null);
                                    _update(r == null ? _s.copyWith(clearPages: true) : _s.copyWith(pages: r));
                                  } on FormatException catch (e) {
                                    setState(() => _rangeError = e.message);
                                  }
                                },
                              ),
                            ),
                          ),
                        if (printer.driver.id == 'zjs' || printer.driver.id == 'pcl')
                          SettingRow(
                            icon: Icons.eco_outlined,
                            title: 'Toner saver',
                            subtitle: 'Lighter, saves toner',
                            divider: false,
                            trailing: Switch(
                              value: _s.tonerSave,
                              onChanged: (v) => _update(_s.copyWith(tonerSave: v)),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            ListenableBuilder(
              listenable: printer,
              builder: (context, _) {
                final n = _pagesToPrint;
                final ready = printer.isReady;
                return BottomBar(
                  child: LlButton(
                    label: !ready
                        ? 'Connect printer to print'
                        : _rangeError != null || n == 0
                        ? 'Select pages to print'
                        : 'Print $n ${n == 1 ? 'page' : 'pages'}',
                    icon: ready ? Icons.print_rounded : Icons.usb_rounded,
                    onPressed: (_rangeError != null || n == 0) ? null : _print,
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _PagePreview extends StatelessWidget {
  const _PagePreview({super.key, required this.image, required this.dimmed});
  final Future<ui.Image> image;
  final bool dimmed;

  static const _grey = ColorFilter.matrix(<double>[
    0.299, 0.587, 0.114, 0, 0, //
    0.299, 0.587, 0.114, 0, 0,
    0.299, 0.587, 0.114, 0, 0,
    0, 0, 0, 1, 0,
  ]);

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
    duration: const Duration(milliseconds: 200),
    opacity: dimmed ? 0.4 : 1,
    child: Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(6),
        boxShadow: const [BoxShadow(color: Color(0x240D1433), blurRadius: 16, offset: Offset(0, 6))],
      ),
      clipBehavior: Clip.antiAlias,
      child: FutureBuilder<ui.Image>(
        future: image,
        builder: (context, snap) {
          if (snap.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Text(
                  'Preview failed\n${snap.error}',
                  textAlign: TextAlign.center,
                  style: AppText.caption.copyWith(color: AppColors.danger),
                ),
              ),
            );
          }
          if (!snap.hasData) {
            return const Center(
              child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)),
            );
          }
          return ColorFiltered(
            colorFilter: _grey,
            child: RawImage(image: snap.data, fit: BoxFit.fill, filterQuality: FilterQuality.medium),
          );
        },
      ),
    ),
  );
}

class _Dots extends StatelessWidget {
  const _Dots({required this.count, required this.index});
  final int count;
  final int index;

  @override
  Widget build(BuildContext context) {
    if (count > 8) {
      return Center(
        child: Text('Page ${index + 1} of $count', style: AppText.label.copyWith(color: AppColors.ink2)),
      );
    }
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < count; i++)
          AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            margin: const EdgeInsets.symmetric(horizontal: 3),
            width: i == index ? 18 : 6,
            height: 6,
            decoration: BoxDecoration(
              color: i == index ? AppColors.primary : AppColors.ink3,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
      ],
    );
  }
}
