import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../net/network_printer.dart';
import '../print/print_source.dart';
import '../printer/zjs_writer.dart';
import '../ui/theme.dart' show AppearanceMode;

class RecentJob {
  RecentJob({required this.title, required this.kind, required this.pages, required this.time, required this.ok});

  factory RecentJob.fromJson(Map<String, dynamic> j) => RecentJob(
    title: j['title'] as String? ?? 'Print job',
    kind: SourceKind.values.firstWhere((k) => k.name == j['kind'], orElse: () => SourceKind.pdf),
    pages: (j['pages'] as num?)?.toInt() ?? 1,
    time: DateTime.tryParse(j['time'] as String? ?? '') ?? DateTime.now(),
    ok: j['ok'] != false,
  );

  final String title;
  final SourceKind kind;
  final int pages;
  final DateTime time;
  final bool ok;

  Map<String, dynamic> toJson() => {
    'title': title,
    'kind': kind.name,
    'pages': pages,
    'time': time.toIso8601String(),
    'ok': ok,
  };
}

/// Persistent defaults and job history.
class AppStore extends ChangeNotifier {
  AppStore(this._prefs) {
    _load();
  }

  static Future<AppStore> open() async => AppStore(await SharedPreferences.getInstance());

  final SharedPreferences _prefs;

  PaperSize paper = PaperSize.a4;
  bool tonerSave = false;
  int density = 3;

  /// Light / dark / follow the phone.
  AppearanceMode appearance = AppearanceMode.system;

  /// Printer language chosen by the user per USB device ("VID:PID" -> driver
  /// id). Absent means "detect automatically".
  Map<String, String> driverOverrides = {};

  /// Print in colour when the printer can (Canon inkjets, IPP printers).
  bool color = true;

  /// Name and driver of the last printer that connected (shown on Home when
  /// nothing is plugged in).
  String? lastPrinterName;
  String? lastDriverName;

  Future<void> rememberPrinter(String name, String driverName) async {
    if (name == lastPrinterName && driverName == lastDriverName) return;
    lastPrinterName = name;
    lastDriverName = driverName;
    await _prefs.setString('lastPrinterName', name);
    await _prefs.setString('lastDriverName', driverName);
    notifyListeners();
  }

  /// Wi-Fi printers the user added, most recent first.
  List<NetworkPrinter> savedPrinters = [];

  /// Id of the Wi-Fi printer to connect to when no USB printer is plugged in.
  String? defaultPrinterId;

  NetworkPrinter? get defaultNetworkPrinter =>
      savedPrinters.where((p) => p.id == defaultPrinterId).firstOrNull ?? savedPrinters.firstOrNull;

  bool isSaved(NetworkPrinter p) => savedPrinters.any((s) => s.id == p.id || s.host == p.host);

  /// Adds or refreshes a saved Wi-Fi printer; [makeDefault] makes it the one
  /// used automatically.
  Future<void> savePrinter(NetworkPrinter p, {bool makeDefault = true}) async {
    final i = savedPrinters.indexWhere((s) => s.id == p.id || s.host == p.host);
    if (i >= 0) {
      final old = savedPrinters[i];
      savedPrinters[i] = p.copyWith(name: old.manual ? old.name : p.name, manual: old.manual || p.manual);
    } else {
      savedPrinters.insert(0, p);
    }
    if (makeDefault || defaultPrinterId == null) defaultPrinterId = p.id;
    await _saveNetwork();
  }

  Future<void> renamePrinter(NetworkPrinter p, String name) async {
    final i = savedPrinters.indexWhere((s) => s.id == p.id);
    if (i < 0) return;
    savedPrinters[i] = savedPrinters[i].copyWith(name: name, manual: true);
    await _saveNetwork();
  }

  Future<void> forgetPrinter(NetworkPrinter p) async {
    savedPrinters.removeWhere((s) => s.id == p.id || s.host == p.host);
    if (defaultPrinterId == p.id) defaultPrinterId = savedPrinters.firstOrNull?.id;
    await _saveNetwork();
  }

  Future<void> setDefaultPrinter(NetworkPrinter p) async {
    defaultPrinterId = p.id;
    await _saveNetwork();
  }

  Future<void> _saveNetwork() async {
    await _prefs.setString('savedPrinters', jsonEncode(savedPrinters.map((p) => p.toJson()).toList()));
    if (defaultPrinterId == null) {
      await _prefs.remove('defaultPrinterId');
    } else {
      await _prefs.setString('defaultPrinterId', defaultPrinterId!);
    }
    notifyListeners();
  }

  String? driverOverride(String vidPid) => driverOverrides[vidPid];

  Future<void> setDriverOverride(String vidPid, String? driverId) async {
    if (driverId == null) {
      driverOverrides.remove(vidPid);
    } else {
      driverOverrides[vidPid] = driverId;
    }
    await _prefs.setString('driverOverrides', jsonEncode(driverOverrides));
    notifyListeners();
  }

  Future<void> setAppearance(AppearanceMode mode) async {
    appearance = mode;
    await _prefs.setString('appearance', mode.name);
    notifyListeners();
  }

  Future<void> setColor(bool value) async {
    color = value;
    await _prefs.setBool('color', value);
    notifyListeners();
  }

  List<RecentJob> recent = [];

  void _load() {
    paper = PaperSize.byName(_prefs.getString('paper'));
    tonerSave = _prefs.getBool('tonerSave') ?? false;
    density = (_prefs.getInt('density') ?? 3).clamp(1, 5);
    appearance = AppearanceMode.values.firstWhere(
      (m) => m.name == _prefs.getString('appearance'),
      orElse: () => AppearanceMode.system,
    );
    color = _prefs.getBool('color') ?? true;
    lastPrinterName = _prefs.getString('lastPrinterName');
    lastDriverName = _prefs.getString('lastDriverName');
    try {
      final raw = _prefs.getString('driverOverrides');
      if (raw != null) driverOverrides = Map<String, String>.from(jsonDecode(raw) as Map);
    } catch (_) {
      driverOverrides = {};
    }
    try {
      final saved = _prefs.getString('savedPrinters');
      if (saved != null) {
        savedPrinters = (jsonDecode(saved) as List)
            .map((e) => NetworkPrinter.fromJson(e as Map<String, dynamic>))
            .toList();
      }
    } catch (_) {
      savedPrinters = [];
    }
    defaultPrinterId = _prefs.getString('defaultPrinterId');
    final raw = _prefs.getString('recent');
    if (raw != null) {
      try {
        recent = (jsonDecode(raw) as List).map((e) => RecentJob.fromJson(e as Map<String, dynamic>)).toList();
      } catch (_) {
        recent = [];
      }
    }
  }

  Future<void> setDefaults({PaperSize? paper, bool? tonerSave, int? density}) async {
    if (paper != null) {
      this.paper = paper;
      await _prefs.setString('paper', paper.name);
    }
    if (tonerSave != null) {
      this.tonerSave = tonerSave;
      await _prefs.setBool('tonerSave', tonerSave);
    }
    if (density != null) {
      this.density = density.clamp(1, 5);
      await _prefs.setInt('density', this.density);
    }
    notifyListeners();
  }

  int get printedToday {
    final now = DateTime.now();
    return recent
        .where((r) => r.ok && r.time.year == now.year && r.time.month == now.month && r.time.day == now.day)
        .fold(0, (a, r) => a + r.pages);
  }

  Future<void> addRecent(RecentJob job) async {
    recent.insert(0, job);
    if (recent.length > 30) recent = recent.sublist(0, 30);
    await _prefs.setString('recent', jsonEncode(recent.map((r) => r.toJson()).toList()));
    notifyListeners();
  }

  Future<void> clearRecent() async {
    recent = [];
    await _prefs.remove('recent');
    notifyListeners();
  }
}
