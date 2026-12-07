import 'dart:async';
import 'dart:typed_data';

import '../net/http_transport.dart';
import 'pixma_scanner.dart' show ScanCancelled, ScanException;

/// Where the paper is scanned from.
enum ScanSource { glass, feeder }

/// What an eSCL scanner can do (from /eSCL/ScannerCapabilities).
class EsclCapabilities {
  EsclCapabilities({
    required this.makeModel,
    required this.hasPlaten,
    required this.hasFeeder,
    required this.feederDuplex,
    required this.resolutions,
    required this.colorModes,
    required this.formats,
    this.maxWidth = 2550,
    this.maxHeight = 3508,
  });

  final String makeModel;
  final bool hasPlaten;
  final bool hasFeeder;
  final bool feederDuplex;
  final List<int> resolutions;

  /// "RGB24", "Grayscale8", "BlackAndWhite1".
  final List<String> colorModes;
  final List<String> formats;

  /// In 1/300 inch.
  final int maxWidth;
  final int maxHeight;

  bool get color => colorModes.contains('RGB24');

  static List<String> _all(String xml, String tag) =>
      RegExp('<(?:[a-zA-Z]+:)?$tag>([^<]*)</(?:[a-zA-Z]+:)?$tag>')
          .allMatches(xml)
          .map((m) => m.group(1)!.trim())
          .toList();

  static String? _section(String xml, String tag) {
    final m = RegExp('<(?:[a-zA-Z]+:)?$tag[ >].*?</(?:[a-zA-Z]+:)?$tag>', dotAll: true).firstMatch(xml);
    return m?.group(0);
  }

  factory EsclCapabilities.parse(String xml) {
    final platen = _section(xml, 'Platen');
    final adf = _section(xml, 'Adf');
    final source = platen ?? adf ?? xml;
    final res = <int>{..._all(source, 'XResolution').map(int.tryParse).whereType<int>()}.toList()..sort();
    int max(String tag, int fallback) {
      final v = _all(source, tag).map(int.tryParse).whereType<int>();
      return v.isEmpty ? fallback : v.reduce((a, b) => a > b ? a : b);
    }

    return EsclCapabilities(
      makeModel: _all(xml, 'MakeAndModel').firstOrNull ?? 'Scanner',
      hasPlaten: platen != null,
      hasFeeder: adf != null,
      feederDuplex: adf != null && (adf.contains('AdfDuplexInputCaps') || adf.contains('DuplexInputCaps')),
      resolutions: res.isEmpty ? const [150, 300, 600] : res,
      colorModes: {..._all(source, 'ColorMode')}.toList(),
      formats: {..._all(source, 'DocumentFormat'), ..._all(source, 'DocumentFormatExt')}.toList(),
      maxWidth: max('MaxWidth', 2550),
      maxHeight: max('MaxHeight', 3508),
    );
  }
}

/// Scanner state from /eSCL/ScannerStatus.
class EsclStatus {
  EsclStatus(this.state, this.adfState);
  final String state; // Idle, Processing, Testing, Stopped, Down
  final String? adfState; // ScannerAdfLoaded, ScannerAdfEmpty, ScannerAdfJam…

  factory EsclStatus.parse(String xml) => EsclStatus(
    EsclCapabilities._all(xml, 'State').firstOrNull ?? 'Idle',
    EsclCapabilities._all(xml, 'AdfState').firstOrNull,
  );

  bool get feederEmpty => adfState == 'ScannerAdfEmpty';
}

/// Driverless scanning with eSCL (Apple AirScan / Mopria Scan), used by
/// most network multifunction printers and by IPP-over-USB devices.
class EsclScanner {
  EsclScanner(this.http, {this.base = '/eSCL', this.sleep = _realSleep});

  final HttpTransport http;
  final String base;
  final Future<void> Function(Duration) sleep;
  bool _cancel = false;
  String? _job;

  static Future<void> _realSleep(Duration d) => Future<void>.delayed(d);

  void cancel() {
    _cancel = true;
    final j = _job;
    if (j != null) {
      http.request('DELETE', j, timeout: const Duration(seconds: 5)).ignore();
    }
  }

  Future<EsclCapabilities> capabilities() async {
    final r = await http.request('GET', '$base/ScannerCapabilities', timeout: const Duration(seconds: 10));
    if (r.status != 200) throw ScanException('The scanner did not answer (HTTP ${r.status})');
    return EsclCapabilities.parse(r.text);
  }

  Future<EsclStatus> status() async {
    final r = await http.request('GET', '$base/ScannerStatus', timeout: const Duration(seconds: 10));
    return EsclStatus.parse(r.text);
  }

  static String settingsXml({
    required ScanSource source,
    required bool duplex,
    required String colorMode,
    required int dpi,
    required int width300,
    required int height300,
    String format = 'image/jpeg',
  }) =>
      '<?xml version="1.0" encoding="UTF-8"?>\n'
      '<scan:ScanSettings xmlns:scan="http://schemas.hp.com/imaging/escl/2011/05/03" '
      'xmlns:pwg="http://www.pwg.org/schemas/2010/12/sm">'
      '<pwg:Version>2.0</pwg:Version>'
      '<pwg:ScanRegions><pwg:ScanRegion>'
      '<pwg:Height>$height300</pwg:Height>'
      '<pwg:ContentRegionUnits>escl:ThreeHundredthsOfInches</pwg:ContentRegionUnits>'
      '<pwg:Width>$width300</pwg:Width>'
      '<pwg:XOffset>0</pwg:XOffset><pwg:YOffset>0</pwg:YOffset>'
      '</pwg:ScanRegion></pwg:ScanRegions>'
      '<pwg:InputSource>${source == ScanSource.feeder ? 'Feeder' : 'Platen'}</pwg:InputSource>'
      '${source == ScanSource.feeder ? '<scan:Duplex>$duplex</scan:Duplex>' : ''}'
      '<scan:ColorMode>$colorMode</scan:ColorMode>'
      '<scan:XResolution>$dpi</scan:XResolution><scan:YResolution>$dpi</scan:YResolution>'
      '<pwg:DocumentFormat>$format</pwg:DocumentFormat>'
      '<scan:DocumentFormatExt>$format</scan:DocumentFormatExt>'
      '</scan:ScanSettings>';

  /// Scans and returns one JPEG per page (several from the feeder).
  Future<List<Uint8List>> scan({
    required EsclCapabilities caps,
    ScanSource source = ScanSource.glass,
    bool duplex = false,
    bool color = true,
    int dpi = 300,
    double widthIn = 210 / 25.4,
    double heightIn = 297 / 25.4,
    void Function(double fraction, String stage)? onProgress,
  }) async {
    _cancel = false;
    final mode = color && caps.colorModes.contains('RGB24')
        ? 'RGB24'
        : caps.colorModes.contains('Grayscale8') || caps.colorModes.isEmpty
        ? 'Grayscale8'
        : caps.colorModes.first;
    final res = caps.resolutions.contains(dpi)
        ? dpi
        : caps.resolutions.reduce((a, b) => (a - dpi).abs() <= (b - dpi).abs() ? a : b);
    final xml = settingsXml(
      source: source,
      duplex: duplex && caps.feederDuplex,
      colorMode: mode,
      dpi: res,
      width300: (widthIn * 300).round().clamp(1, caps.maxWidth),
      height300: (heightIn * 300).round().clamp(1, caps.maxHeight),
    );
    onProgress?.call(0.02, 'Starting');

    // Create the job; the scanner may be busy for a while (warming up,
    // another job), so retry.
    HttpReply created;
    var tries = 0;
    while (true) {
      if (_cancel) throw const ScanCancelled();
      created = await http.request(
        'POST',
        '$base/ScanJobs',
        headers: const {'Content-Type': 'text/xml'},
        body: [Uint8List.fromList(xml.codeUnits)],
      );
      if (created.status == 201 || created.status == 200) break;
      if (created.status == 409 || created.status == 503) {
        if (source == ScanSource.feeder) {
          final st = await status().catchError((_) => EsclStatus('Idle', null));
          if (st.feederEmpty) throw const ScanException('Feeder is empty. Load your pages and try again.');
        }
        if (++tries > 20) throw const ScanException('The scanner is busy. Try again in a moment.');
        onProgress?.call(0.04, 'Scanner busy, waiting');
        await sleep(const Duration(seconds: 2));
        continue;
      }
      throw ScanException('The scanner refused the job (HTTP ${created.status})');
    }
    final loc = created.header('location');
    if (loc == null || loc.isEmpty) throw const ScanException('The scanner did not create a job');
    final job = pathOf(loc).replaceAll(RegExp(r'/$'), '');
    _job = job;

    final pages = <Uint8List>[];
    var waits = 0;
    try {
      while (true) {
        if (_cancel) throw const ScanCancelled();
        onProgress?.call(
          source == ScanSource.feeder ? (0.1 + pages.length * 0.15).clamp(0.1, 0.95) : 0.3,
          pages.isEmpty ? 'Scanning' : 'Scanning page ${pages.length + 1}',
        );
        final r = await http.request('GET', '$job/NextDocument', timeout: const Duration(minutes: 3));
        if (r.status == 200 && r.body.isNotEmpty) {
          pages.add(r.body);
          waits = 0;
          if (source == ScanSource.glass) break;
          continue;
        }
        if (r.status == 404 || r.status == 410) {
          if (pages.isEmpty) {
            final st = await status().catchError((_) => EsclStatus('Idle', null));
            if (st.feederEmpty) throw const ScanException('Feeder is empty. Load your pages and try again.');
            throw const ScanException('The scanner returned no pages');
          }
          break;
        }
        if (r.status == 503 && ++waits < 60) {
          await sleep(const Duration(seconds: 1));
          continue;
        }
        throw ScanException('Scanning failed (HTTP ${r.status})');
      }
    } finally {
      _job = null;
      if (source == ScanSource.glass || _cancel) {
        http.request('DELETE', job, timeout: const Duration(seconds: 5)).ignore();
      }
    }
    onProgress?.call(1, 'Done');
    return pages;
  }
}
