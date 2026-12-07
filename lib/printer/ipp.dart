import 'dart:convert';
import 'dart:typed_data';

/// Minimal IPP/2.0 binary encoding (RFC 8010) for Get-Printer-Attributes and
/// Print-Job over IPP-USB.
abstract final class IppTag {
  static const operationAttributes = 0x01;
  static const jobAttributes = 0x02;
  static const endOfAttributes = 0x03;
  static const printerAttributes = 0x04;
  static const integer = 0x21;
  static const boolean = 0x22;
  static const enumValue = 0x23;
  static const octetString = 0x30;
  static const resolution = 0x32;
  static const rangeOfInteger = 0x33;
  static const textWithoutLanguage = 0x41;
  static const nameWithoutLanguage = 0x42;
  static const keyword = 0x44;
  static const uri = 0x45;
  static const charset = 0x47;
  static const naturalLanguage = 0x48;
  static const mimeMediaType = 0x49;
}

abstract final class IppOp {
  static const printJob = 0x0002;
  static const getPrinterAttributes = 0x000B;
}

class IppAttribute {
  IppAttribute(this.tag, this.name, this.values);
  final int tag;
  final String name;
  final List<Object> values;
}

class IppRequest {
  IppRequest(this.operation, this.requestId);
  final int operation;
  final int requestId;
  final List<(int group, IppAttribute attr)> attributes = [];

  void add(int group, int tag, String name, Object value) =>
      attributes.add((group, IppAttribute(tag, name, value is List<Object> ? value : [value])));

  /// Standard operation attributes every request starts with.
  static IppRequest standard(int op, int id, {String uri = 'ipp://localhost/ipp/print'}) {
    final r = IppRequest(op, id);
    r.add(IppTag.operationAttributes, IppTag.charset, 'attributes-charset', 'utf-8');
    r.add(IppTag.operationAttributes, IppTag.naturalLanguage, 'attributes-natural-language', 'en');
    r.add(IppTag.operationAttributes, IppTag.uri, 'printer-uri', uri);
    return r;
  }

  Uint8List encode() {
    final b = BytesBuilder(); // copies: the scratch ByteData is reused
    final bd = ByteData(8);
    void u16(int v) {
      bd.setUint16(0, v);
      b.add(Uint8List.sublistView(bd, 0, 2));
    }

    void u32(int v) {
      bd.setInt32(0, v);
      b.add(Uint8List.sublistView(bd, 0, 4));
    }

    b.add([2, 0]); // version 2.0
    u16(operation);
    u32(requestId);
    int? group;
    for (final (g, a) in attributes) {
      if (g != group) {
        b.addByte(g);
        group = g;
      }
      var first = true;
      for (final v in a.values) {
        b.addByte(a.tag);
        final name = first ? utf8.encode(a.name) : const <int>[];
        u16(name.length);
        b.add(name);
        first = false;
        switch (a.tag) {
          case IppTag.integer || IppTag.enumValue:
            u16(4);
            u32(v as int);
          case IppTag.boolean:
            u16(1);
            b.addByte((v as bool) ? 1 : 0);
          default:
            final s = utf8.encode(v as String);
            u16(s.length);
            b.add(s);
        }
      }
    }
    b.addByte(IppTag.endOfAttributes);
    return b.toBytes();
  }
}

class IppResponse {
  IppResponse(this.statusCode, this.requestId, this.groups);

  final int statusCode;
  final int requestId;

  /// group tag -> attribute name -> values
  final List<(int, Map<String, List<Object>>)> groups;

  bool get ok => statusCode < 0x0100;

  Map<String, List<Object>> group(int tag) => groups
      .where((g) => g.$1 == tag)
      .fold(<String, List<Object>>{}, (m, g) => m..addAll(g.$2));

  List<Object> printerAttr(String name) => group(IppTag.printerAttributes)[name] ?? const [];

  List<String> strings(String name) => printerAttr(name).map((v) => '$v').toList();

  static IppResponse decode(Uint8List data) {
    if (data.length < 9) throw const FormatException('IPP response too short');
    final bd = ByteData.sublistView(data);
    final status = bd.getUint16(2);
    final reqId = bd.getUint32(4);
    var p = 8;
    final groups = <(int, Map<String, List<Object>>)>[];
    Map<String, List<Object>>? cur;
    String? lastName;
    while (p < data.length) {
      final tag = data[p++];
      if (tag == IppTag.endOfAttributes) break;
      if (tag < 0x10) {
        cur = {};
        groups.add((tag, cur));
        lastName = null;
        continue;
      }
      if (p + 2 > data.length) break;
      final nl = bd.getUint16(p);
      p += 2;
      final name = nl > 0 ? utf8.decode(data.sublist(p, p + nl), allowMalformed: true) : lastName;
      p += nl;
      final vl = bd.getUint16(p);
      p += 2;
      final raw = data.sublist(p, p + vl);
      p += vl;
      Object value;
      switch (tag) {
        case IppTag.integer || IppTag.enumValue:
          value = vl == 4 ? ByteData.sublistView(raw).getInt32(0) : 0;
        case IppTag.boolean:
          value = vl > 0 && raw[0] != 0;
        case IppTag.resolution:
          final r = ByteData.sublistView(raw);
          value = vl >= 9 ? '${r.getInt32(0)}x${r.getInt32(4)}' : '';
        case IppTag.rangeOfInteger:
          final r = ByteData.sublistView(raw);
          value = vl >= 8 ? '${r.getInt32(0)}-${r.getInt32(4)}' : '';
        default:
          value = utf8.decode(raw, allowMalformed: true);
      }
      if (name == null || cur == null) continue;
      (cur[name] ??= []).add(value);
      lastName = name;
    }
    return IppResponse(status, reqId, groups);
  }
}

/// Builds the HTTP/1.1 request head for an IPP POST over USB.
Uint8List httpPostHead(int contentLength, {String path = '/ipp/print'}) => ascii.encode(
    'POST $path HTTP/1.1\r\n'
    'Host: localhost\r\n'
    'Content-Type: application/ipp\r\n'
    'Content-Length: $contentLength\r\n'
    'Connection: keep-alive\r\n'
    '\r\n');

/// What the app needs to know about an IPP printer.
class IppPrinterInfo {
  IppPrinterInfo({
    required this.formats,
    required this.colorSupported,
    required this.makeModel,
    required this.state,
    required this.stateReasons,
    required this.media,
    this.name,
    this.location,
    this.deviceId,
    this.uuid,
    this.stateMessage,
    this.sides = const [],
    this.urf = const [],
    this.markers = const [],
    this.pwgResolutions = const [],
  });

  factory IppPrinterInfo.from(IppResponse r) {
    final names = r.strings('marker-names');
    final levels = r.printerAttr('marker-levels');
    final colors = r.strings('marker-colors');
    final markers = <IppMarker>[
      for (var i = 0; i < names.length; i++)
        IppMarker(names[i], i < levels.length && levels[i] is int ? levels[i] as int : -1,
            i < colors.length ? colors[i] : ''),
    ];
    String? first(String n) {
      final v = r.strings(n).firstOrNull?.trim();
      return v == null || v.isEmpty ? null : v;
    }

    return IppPrinterInfo(
      formats: r.strings('document-format-supported'),
      colorSupported: r.printerAttr('color-supported').any((v) => v == true),
      makeModel: first('printer-make-and-model') ?? first('printer-info') ?? 'IPP printer',
      state: (r.printerAttr('printer-state').firstOrNull as int?) ?? 3,
      stateReasons: r.strings('printer-state-reasons'),
      media: r.strings('media-supported'),
      name: first('printer-name'),
      location: first('printer-location'),
      deviceId: first('printer-device-id'),
      uuid: first('printer-uuid'),
      stateMessage: first('printer-state-message'),
      sides: r.strings('sides-supported'),
      urf: r.strings('urf-supported'),
      markers: markers,
      pwgResolutions: [
        for (final s in r.strings('pwg-raster-document-resolution-supported'))
          if (int.tryParse(s.split('x').first) case final int d) d,
      ],
    );
  }

  final List<String> formats;
  final bool colorSupported;
  final String makeModel;

  /// 3 idle, 4 processing, 5 stopped.
  final int state;
  final List<String> stateReasons;
  final List<String> media;
  final String? name;
  final String? location;

  /// IEEE 1284 device ID ("MFG:HP;MDL:…;CMD:…"), when the printer reports it.
  final String? deviceId;
  final String? uuid;
  final String? stateMessage;
  final List<String> sides;

  /// Apple raster capabilities ("W8", "SRGB24", "RS300"…).
  final List<String> urf;
  final List<IppMarker> markers;

  /// Resolutions (dpi) accepted for PWG raster.
  final List<int> pwgResolutions;

  /// Resolutions accepted for Apple raster ("RS300-600").
  List<int> get urfResolutions => [
        for (final u in urf)
          if (u.startsWith('RS')) ...u.substring(2).split('-').map(int.tryParse).whereType<int>(),
      ];

  /// Raster resolution to use for [format]: 300 dpi when the printer takes
  /// it, otherwise the nearest supported value.
  int dpiFor(String format) {
    final c = switch (format) {
      'image/urf' => urfResolutions,
      'image/pwg-raster' => pwgResolutions,
      _ => const <int>[],
    };
    if (c.isEmpty || c.contains(300)) return 300;
    final above = c.where((d) => d > 300).toList()..sort();
    return above.isNotEmpty ? above.first : c.reduce((a, b) => a > b ? a : b);
  }

  bool get duplexSupported => sides.any((s) => s.startsWith('two-sided'));

  /// Best raster format this app can produce for the printer.
  String? get bestFormat {
    if (formats.contains('image/pwg-raster')) return 'image/pwg-raster';
    if (formats.contains('image/urf')) return 'image/urf';
    if (formats.contains('image/jpeg')) return 'image/jpeg';
    return null;
  }

  /// Problems worth telling the user about, most important first.
  List<PrinterAlert> get alerts {
    final out = <PrinterAlert>[];
    for (final raw in stateReasons) {
      final severe = raw.endsWith('-error') || (!raw.endsWith('-warning') && !raw.endsWith('-report'));
      final k = raw.replaceAll(RegExp(r'-(error|warning|report)$'), '');
      final text = switch (k) {
        'none' => null,
        'media-empty' || 'media-needed' => 'Out of paper — load paper in the tray',
        'media-jam' => 'Paper jam — clear the jammed paper',
        'door-open' || 'cover-open' => 'A door or cover is open',
        'toner-empty' => 'Toner is empty',
        'toner-low' => 'Toner is low',
        'marker-supply-empty' => 'Ink or toner is empty',
        'marker-supply-low' => 'Ink or toner is low',
        'input-tray-missing' => 'A paper tray is missing',
        'output-area-full' => 'Output tray is full',
        'offline' || 'shutdown' => 'The printer is offline',
        'paused' => 'The printer is paused',
        'spool-area-full' => 'The printer is busy (queue full)',
        'connecting-to-device' => null,
        _ => null,
      };
      if (text != null) out.add(PrinterAlert(text, severe && !k.endsWith('-low') && k != 'toner-low' && k != 'marker-supply-low'));
    }
    for (final m in markers) {
      if (m.level >= 0 && m.level <= 15 && !out.any((a) => a.text.contains('low') || a.text.contains('empty'))) {
        out.add(PrinterAlert('${m.name} is low (${m.level}%)', false));
      }
    }
    out.sort((a, b) => (b.severe ? 1 : 0) - (a.severe ? 1 : 0));
    return out;
  }
}

/// An ink/toner supply.
class IppMarker {
  const IppMarker(this.name, this.level, this.color);
  final String name;

  /// 0..100, or negative when unknown.
  final int level;
  final String color;
}

class PrinterAlert {
  const PrinterAlert(this.text, this.severe);
  final String text;

  /// Printing cannot continue until it is fixed.
  final bool severe;
}

const _printerAttributes = <Object>[
  'document-format-supported',
  'color-supported',
  'printer-make-and-model',
  'printer-name',
  'printer-info',
  'printer-location',
  'printer-device-id',
  'printer-uuid',
  'printer-state',
  'printer-state-reasons',
  'printer-state-message',
  'media-supported',
  'sides-supported',
  'urf-supported',
  'marker-names',
  'marker-levels',
  'marker-colors',
  'pwg-raster-document-resolution-supported',
  'pwg-raster-document-type-supported',
];

IppRequest getPrinterAttributesRequest(int id, {String uri = 'ipp://localhost/ipp/print'}) {
  final r = IppRequest.standard(IppOp.getPrinterAttributes, id, uri: uri);
  r.add(IppTag.operationAttributes, IppTag.keyword, 'requested-attributes', _printerAttributes);
  return r;
}

IppRequest printJobRequest(int id,
    {required String jobName,
    required String format,
    bool color = false,
    String? media,
    int copies = 1,
    bool duplex = false,
    String uri = 'ipp://localhost/ipp/print'}) {
  final r = IppRequest.standard(IppOp.printJob, id, uri: uri);
  r.add(IppTag.operationAttributes, IppTag.nameWithoutLanguage, 'requesting-user-name', 'printlink');
  r.add(IppTag.operationAttributes, IppTag.nameWithoutLanguage, 'job-name', jobName);
  r.add(IppTag.operationAttributes, IppTag.mimeMediaType, 'document-format', format);
  if (media != null) r.add(IppTag.jobAttributes, IppTag.keyword, 'media', media);
  r.add(IppTag.jobAttributes, IppTag.keyword, 'print-color-mode', color ? 'color' : 'monochrome');
  if (duplex) r.add(IppTag.jobAttributes, IppTag.keyword, 'sides', 'two-sided-long-edge');
  if (copies > 1) r.add(IppTag.jobAttributes, IppTag.integer, 'copies', copies);
  return r;
}
