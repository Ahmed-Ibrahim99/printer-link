/// IEEE 1284 device id, e.g.
/// `MFG:Hewlett-Packard;MDL:HP LaserJet Professional P1102;CMD:ZJS,...;CLS:PRINTER;`
class DeviceId {
  DeviceId(this.raw, this.fields);

  factory DeviceId.parse(String? raw) {
    final fields = <String, String>{};
    if (raw != null) {
      for (final part in raw.split(';')) {
        final i = part.indexOf(':');
        if (i <= 0) continue;
        fields[part.substring(0, i).trim().toUpperCase()] = part.substring(i + 1).trim();
      }
    }
    return DeviceId(raw ?? '', fields);
  }

  final String raw;
  final Map<String, String> fields;

  String? _any(List<String> keys) {
    for (final k in keys) {
      final v = fields[k];
      if (v != null && v.isNotEmpty) return v;
    }
    return null;
  }

  String? get manufacturer => _any(['MFG', 'MANUFACTURER']);
  String? get model => _any(['MDL', 'MODEL']);
  String? get description => _any(['DES', 'DESCRIPTION']);
  String? get firmware => _any(['FWVER', 'FIRMWARE']);
  String? get serial => _any(['SN', 'SERN', 'SERIALNUMBER']);

  List<String> get commandSets =>
      (_any(['CMD', 'COMMAND SET']) ?? '').split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();

  /// Short friendly model name: "HP LaserJet Professional P1102" -> "HP LaserJet P1102".
  String get friendlyName {
    final m = model ?? description;
    if (m == null) return 'USB printer';
    var n = m.replaceAll('Professional ', '').replaceAll('  ', ' ').trim();
    final mfg = (manufacturer ?? '').trim();
    final brand = mfg.toLowerCase().contains('hewlett') ? 'HP' : mfg.split(RegExp(r'\s+')).first;
    if (brand.isNotEmpty && !n.toLowerCase().startsWith(brand.toLowerCase())) n = '$brand $n';
    return n;
  }

  bool get isHp =>
      (manufacturer ?? '').toLowerCase().contains('hewlett') ||
      (manufacturer ?? '').toUpperCase() == 'HP' ||
      (model ?? '').toUpperCase().startsWith('HP');

  /// Printers known to speak the ZjStream dialect implemented by PrintLink
  /// (foo2zjs model 2: LaserJet Pro P1100 / P1560 / P1600 families).
  static final RegExp _supported = RegExp(r'P\s?1(10[2-9]|56[0-9]|60[0-9])', caseSensitive: false);

  PrinterSupport get support {
    final text = '${model ?? ''} ${description ?? ''}';
    if (_supported.hasMatch(text)) return PrinterSupport.supported;
    if (commandSets.any((c) => c.toUpperCase().contains('ZJS'))) return PrinterSupport.likely;
    return PrinterSupport.unknown;
  }
}

enum PrinterSupport {
  /// Verified family (P1102 / P1102w / P1106 / P1108 / P1566 / P1606dn).
  supported,

  /// Reports the ZjStream command set; probably works.
  likely,

  /// Unknown language; printing will most likely produce nothing.
  unknown,
}

/// USB printer class GET_PORT_STATUS bits.
class PortStatus {
  const PortStatus(this.value);
  final int value;
  bool get paperEmpty => value & 0x20 != 0;
  bool get selected => value & 0x10 != 0;
  bool get noError => value & 0x08 != 0;
}
