import '../printer/ipp.dart';

/// A printer (and possibly scanner) reachable over the network.
class NetworkPrinter {
  NetworkPrinter({
    required this.host,
    required this.name,
    this.model,
    this.ippPort,
    this.ippPath = '/ipp/print',
    this.ippTls = false,
    this.rawPort,
    this.esclPort,
    this.esclPath = '/eSCL',
    this.esclTls = false,
    this.uuid,
    this.formats = const [],
    this.color,
    this.duplex,
    this.location,
    this.direct = false,
    this.manual = false,
    this.lastSeen,
  });

  /// IPv4 address (or host name) used to connect.
  final String host;

  /// Name shown to the user (mDNS instance name or user's label).
  final String name;

  /// Make and model, when known ("HP OfficeJet Pro 8020 series").
  final String? model;

  /// IPP (or IPPS when [ippTls]) port, null when the printer has no IPP.
  final int? ippPort;
  final String ippPath;
  final bool ippTls;

  /// AppSocket / JetDirect port (usually 9100), null when not offered.
  final int? rawPort;

  /// eSCL (AirScan) scanner, null when the device has no network scanner.
  final int? esclPort;
  final String esclPath;
  final bool esclTls;

  final String? uuid;

  /// Document formats from the mDNS "pdl" key.
  final List<String> formats;
  final bool? color;
  final bool? duplex;
  final String? location;

  /// Found on a Wi-Fi Direct network (DIRECT-xx-…).
  final bool direct;

  /// Added by IP address rather than discovered.
  final bool manual;
  final DateTime? lastSeen;

  /// Stable identity for saving and de-duplicating.
  String get id => uuid != null && uuid!.isNotEmpty ? 'uuid:${uuid!.toLowerCase()}' : 'host:$host';

  bool get hasIpp => ippPort != null;
  bool get hasRaw => rawPort != null;
  bool get hasScanner => esclPort != null;

  String get ippUri => '${ippTls ? 'ipps' : 'ipp'}://${host.contains(':') ? '[$host]' : host}:$ippPort$ippPath';

  /// "IPP Everywhere", "AirPrint", "RAW 9100"… for the UI.
  String get protocolLabel {
    if (hasIpp) {
      if (formats.contains('image/pwg-raster')) return ippTls ? 'IPP Everywhere (secure)' : 'IPP Everywhere';
      if (formats.contains('image/urf')) return 'AirPrint';
      return ippTls ? 'IPPS' : 'IPP';
    }
    if (hasRaw) return 'RAW $rawPort';
    return 'Network';
  }

  NetworkPrinter copyWith({
    String? host,
    String? name,
    String? model,
    int? ippPort,
    String? ippPath,
    bool? ippTls,
    int? rawPort,
    int? esclPort,
    String? esclPath,
    bool? esclTls,
    String? uuid,
    List<String>? formats,
    bool? color,
    bool? duplex,
    String? location,
    bool? direct,
    bool? manual,
    DateTime? lastSeen,
  }) => NetworkPrinter(
    host: host ?? this.host,
    name: name ?? this.name,
    model: model ?? this.model,
    ippPort: ippPort ?? this.ippPort,
    ippPath: ippPath ?? this.ippPath,
    ippTls: ippTls ?? this.ippTls,
    rawPort: rawPort ?? this.rawPort,
    esclPort: esclPort ?? this.esclPort,
    esclPath: esclPath ?? this.esclPath,
    esclTls: esclTls ?? this.esclTls,
    uuid: uuid ?? this.uuid,
    formats: formats ?? this.formats,
    color: color ?? this.color,
    duplex: duplex ?? this.duplex,
    location: location ?? this.location,
    direct: direct ?? this.direct,
    manual: manual ?? this.manual,
    lastSeen: lastSeen ?? this.lastSeen,
  );

  /// Adds what the printer reported about itself over IPP.
  NetworkPrinter withIpp(IppPrinterInfo info, {String? ippPath}) => copyWith(
    ippPath: ippPath,
    model: info.makeModel != 'IPP printer' ? info.makeModel : null,
    uuid: uuid ?? info.uuid?.replaceFirst('urn:uuid:', ''),
    formats: {...formats, ...info.formats}.toList(),
    color: info.colorSupported,
    duplex: info.duplexSupported,
    location: location ?? info.location,
  );

  /// The same printer without IPP (it only answered on the raw port).
  NetworkPrinter withoutIpp() => NetworkPrinter.fromJson(toJson()..remove('ippPort'));

  /// Combines what two discoveries of the same device found.
  NetworkPrinter merge(NetworkPrinter o) {
    // Prefer plain IPP / eSCL over TLS: no certificate trouble on local networks.
    final ownIpp = ippPort != null && (o.ippPort == null || !ippTls || o.ippTls);
    final ownEscl = esclPort != null && (o.esclPort == null || !esclTls || o.esclTls);
    return NetworkPrinter(
      host: host,
      name: manual || !name.startsWith('Printer at ') ? name : o.name,
      model: model ?? o.model,
      ippPort: ownIpp ? ippPort : o.ippPort,
      ippPath: ownIpp ? ippPath : o.ippPath,
      ippTls: ownIpp ? ippTls : o.ippTls,
      rawPort: rawPort ?? o.rawPort,
      esclPort: ownEscl ? esclPort : o.esclPort,
      esclPath: ownEscl ? esclPath : o.esclPath,
      esclTls: ownEscl ? esclTls : o.esclTls,
      uuid: uuid ?? o.uuid,
      formats: {...formats, ...o.formats}.toList(),
      color: color ?? o.color,
      duplex: duplex ?? o.duplex,
      location: location ?? o.location,
      direct: direct || o.direct,
      manual: manual || o.manual,
      lastSeen: lastSeen ?? o.lastSeen,
    );
  }

  Map<String, dynamic> toJson() => {
    'host': host,
    'name': name,
    if (model != null) 'model': model,
    if (ippPort != null) 'ippPort': ippPort,
    'ippPath': ippPath,
    'ippTls': ippTls,
    if (rawPort != null) 'rawPort': rawPort,
    if (esclPort != null) 'esclPort': esclPort,
    'esclPath': esclPath,
    'esclTls': esclTls,
    if (uuid != null) 'uuid': uuid,
    'formats': formats,
    if (color != null) 'color': color,
    if (duplex != null) 'duplex': duplex,
    if (location != null) 'location': location,
    'direct': direct,
    'manual': manual,
    if (lastSeen != null) 'lastSeen': lastSeen!.toIso8601String(),
  };

  factory NetworkPrinter.fromJson(Map<String, dynamic> j) => NetworkPrinter(
    host: j['host'] as String,
    name: j['name'] as String? ?? j['host'] as String,
    model: j['model'] as String?,
    ippPort: (j['ippPort'] as num?)?.toInt(),
    ippPath: j['ippPath'] as String? ?? '/ipp/print',
    ippTls: j['ippTls'] == true,
    rawPort: (j['rawPort'] as num?)?.toInt(),
    esclPort: (j['esclPort'] as num?)?.toInt(),
    esclPath: j['esclPath'] as String? ?? '/eSCL',
    esclTls: j['esclTls'] == true,
    uuid: j['uuid'] as String?,
    formats: (j['formats'] as List?)?.cast<String>() ?? const [],
    color: j['color'] as bool?,
    duplex: j['duplex'] as bool?,
    location: j['location'] as String?,
    direct: j['direct'] == true,
    manual: j['manual'] == true,
    lastSeen: DateTime.tryParse(j['lastSeen'] as String? ?? ''),
  );

  /// Builds a printer from one DNS-SD service record.
  ///
  /// [type] is the service type ("_ipp._tcp", "_ipps._tcp",
  /// "_pdl-datastream._tcp", "_uscan._tcp", "_uscans._tcp") and [txt] its TXT
  /// keys (lower-cased).
  static NetworkPrinter? fromService({
    required String type,
    required String instance,
    required String host,
    required int port,
    Map<String, String> txt = const {},
  }) {
    final t = type.toLowerCase().replaceAll(RegExp(r'\.$'), '').replaceAll('.local', '');
    String path(String? rp, String fallback) {
      final p = (rp ?? '').trim();
      if (p.isEmpty) return fallback;
      return p.startsWith('/') ? p : '/$p';
    }

    bool? flag(String k) => switch (txt[k]?.toUpperCase()) {
      'T' || 'TRUE' || '1' => true,
      'F' || 'FALSE' || '0' => false,
      _ => null,
    };
    final pdl = (txt['pdl'] ?? '').split(',').map((s) => s.trim().toLowerCase()).where((s) => s.isNotEmpty).toList();
    final model = txt['ty'] ?? txt['product']?.replaceAll(RegExp(r'^\(|\)$'), '');
    final uuid = txt['uuid'];
    final base = NetworkPrinter(
      host: host,
      // "HP OfficeJet Pro 8020 [A1B2C3]" -> "HP OfficeJet Pro 8020"
      name: instance.replaceAll(RegExp(r'\s*[\[(][0-9A-Fa-f]{4,}[\])]$'), ''),
      model: model == null || model.isEmpty ? null : model,
      uuid: uuid == null || uuid.isEmpty ? null : uuid,
      formats: pdl,
      color: flag('color') ?? (txt['cs']?.contains('color') == true ? true : null),
      duplex: flag('duplex'),
      location: txt['note']?.isNotEmpty == true ? txt['note'] : null,
      direct: instance.toUpperCase().startsWith('DIRECT-'),
      lastSeen: DateTime.now(),
    );
    if (t.startsWith('_ipps.')) {
      return base.copyWith(ippPort: port, ippTls: true, ippPath: path(txt['rp'], '/ipp/print'));
    }
    if (t.startsWith('_ipp.')) return base.copyWith(ippPort: port, ippPath: path(txt['rp'], '/ipp/print'));
    if (t.startsWith('_pdl-datastream.')) return base.copyWith(rawPort: port);
    if (t.startsWith('_uscans.')) {
      return base.copyWith(esclPort: port, esclTls: true, esclPath: path(txt['rs'], '/eSCL'));
    }
    if (t.startsWith('_uscan.')) return base.copyWith(esclPort: port, esclPath: path(txt['rs'], '/eSCL'));
    return null;
  }

  @override
  String toString() => 'NetworkPrinter($name @ $host ipp=$ippPort raw=$rawPort escl=$esclPort)';
}
