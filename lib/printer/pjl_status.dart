/// Parses unsolicited PJL status messages sent back by the printer, e.g.
///
///     @PJL USTATUS DEVICE
///     CODE=10001
///     DISPLAY="Ready"
///     ONLINE=TRUE
class PjlStatus {
  PjlStatus({this.code, this.display, this.online, this.kind, this.page});

  final int? code;
  final String? display;
  final bool? online;

  /// DEVICE, JOB, PAGE, TIMED ...
  final String? kind;
  final int? page;

  static PjlStatus? parse(String text) {
    if (!text.contains('@PJL')) return null;
    int? code;
    String? display;
    bool? online;
    String? kind;
    int? page;
    for (final rawLine in text.split(RegExp(r'[\r\n]+'))) {
      final line = rawLine.trim();
      if (line.startsWith('@PJL')) {
        final m = RegExp(r'@PJL\s+(?:USTATUS|INFO)\s+(\w+)').firstMatch(line);
        if (m != null) kind = m.group(1)!.toUpperCase();
        continue;
      }
      final i = line.indexOf('=');
      if (i <= 0) {
        // PAGE messages contain just the page number on its own line
        final n = int.tryParse(line);
        if (n != null && kind == 'PAGE') page = n;
        continue;
      }
      final key = line.substring(0, i).trim().toUpperCase();
      var value = line.substring(i + 1).trim();
      if (value.startsWith('"') && value.endsWith('"') && value.length >= 2) {
        value = value.substring(1, value.length - 1);
      }
      switch (key) {
        case 'CODE':
          code = int.tryParse(value);
        case 'DISPLAY':
          display = value;
        case 'ONLINE':
          online = value.toUpperCase() == 'TRUE';
      }
    }
    return PjlStatus(code: code, display: display, online: online, kind: kind, page: page);
  }

  /// Rough classification of HP PJL status codes.
  PjlCondition get condition {
    final c = code;
    if (c == null) return PjlCondition.unknown;
    if (c == 10001 || c == 10000 || c == 10005 || c == 10006) return PjlCondition.ready;
    if (c >= 10002 && c <= 10099) return PjlCondition.busy;
    if (c >= 40000 && c < 41000 && (c == 40021 || c == 40022 || c == 40038)) {
      return PjlCondition.doorOpen;
    }
    if (c >= 41000 && c < 42000) return PjlCondition.paperOut;
    if (c >= 42000 && c < 43000) return PjlCondition.paperJam;
    if (c >= 30000 && c < 40000) return PjlCondition.warning;
    if (c >= 40000 && c < 60000) return PjlCondition.error;
    return PjlCondition.unknown;
  }

  String get friendly {
    switch (condition) {
      case PjlCondition.ready:
        return 'Ready';
      case PjlCondition.busy:
        return display?.isNotEmpty == true ? _title(display!) : 'Busy';
      case PjlCondition.paperOut:
        return 'Load paper';
      case PjlCondition.paperJam:
        return 'Paper jam';
      case PjlCondition.doorOpen:
        return 'Door open';
      case PjlCondition.warning:
      case PjlCondition.error:
      case PjlCondition.unknown:
        return display?.isNotEmpty == true ? _title(display!) : 'Status ${code ?? '?'}';
    }
  }

  static String _title(String s) {
    final t = s.toLowerCase();
    return t.isEmpty ? t : t[0].toUpperCase() + t.substring(1);
  }
}

enum PjlCondition { ready, busy, paperOut, paperJam, doorOpen, warning, error, unknown }
