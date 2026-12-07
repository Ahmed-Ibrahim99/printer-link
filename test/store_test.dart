import 'package:flutter_test/flutter_test.dart';
import 'package:printlink/data/app_store.dart';
import 'package:printlink/net/network_printer.dart';
import 'package:printlink/print/print_source.dart';
import 'package:printlink/printer/zjs_writer.dart';
import 'package:printlink/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  NetworkPrinter printer(String host, {String? uuid, String name = 'Printer', bool manual = false}) =>
      NetworkPrinter(host: host, name: name, ippPort: 631, uuid: uuid, manual: manual);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('defaults on first start', () async {
    final s = await AppStore.open();
    expect(s.paper, PaperSize.a4);
    expect(s.tonerSave, isFalse);
    expect(s.density, 3);
    expect(s.appearance, AppearanceMode.system);
    expect(s.color, isTrue);
    expect(s.savedPrinters, isEmpty);
    expect(s.defaultNetworkPrinter, isNull);
    expect(s.recent, isEmpty);
    expect(s.lastPrinterName, isNull);
  });

  test('settings survive a restart', () async {
    final s = await AppStore.open();
    await s.setDefaults(paper: PaperSize.letter, tonerSave: true, density: 9);
    await s.setAppearance(AppearanceMode.dark);
    await s.setColor(false);
    await s.setDriverOverride('03F0:002A', 'pcl');
    await s.rememberPrinter('HP LaserJet P1102', 'HP ZjStream');

    final r = await AppStore.open();
    expect(r.paper, PaperSize.letter);
    expect(r.tonerSave, isTrue);
    expect(r.density, 5, reason: 'clamped to 1..5');
    expect(r.appearance, AppearanceMode.dark);
    expect(r.color, isFalse);
    expect(r.driverOverride('03F0:002A'), 'pcl');
    expect(r.lastPrinterName, 'HP LaserJet P1102');
    expect(r.lastDriverName, 'HP ZjStream');

    await r.setDriverOverride('03F0:002A', null);
    expect((await AppStore.open()).driverOverride('03F0:002A'), isNull);
  });

  test('saved Wi-Fi printers: add, update, rename, default, forget', () async {
    final s = await AppStore.open();
    var notified = 0;
    s.addListener(() => notified++);

    await s.savePrinter(printer('10.0.0.1', uuid: 'a', name: 'HP'));
    await s.savePrinter(printer('10.0.0.2', uuid: 'b', name: 'Canon'), makeDefault: false);
    expect(s.savedPrinters.map((p) => p.name), ['Canon', 'HP']);
    expect(s.defaultNetworkPrinter!.name, 'HP');
    expect(s.isSaved(printer('10.0.0.2')), isTrue, reason: 'matched by address');

    // same device rediscovered with a new address keeps its slot
    await s.savePrinter(printer('10.0.0.9', uuid: 'a', name: 'HP OfficeJet'));
    expect(s.savedPrinters, hasLength(2));
    expect(s.savedPrinters.firstWhere((p) => p.uuid == 'a').host, '10.0.0.9');

    await s.renamePrinter(s.savedPrinters.firstWhere((p) => p.uuid == 'a'), 'Office');
    // a later discovery must not overwrite the user's name
    await s.savePrinter(printer('10.0.0.9', uuid: 'a', name: 'HP OfficeJet Pro 8020'));
    expect(s.savedPrinters.firstWhere((p) => p.uuid == 'a').name, 'Office');

    await s.setDefaultPrinter(s.savedPrinters.firstWhere((p) => p.uuid == 'b'));
    expect(s.defaultNetworkPrinter!.name, 'Canon');

    final reloaded = await AppStore.open();
    expect(reloaded.savedPrinters.map((p) => p.name).toSet(), {'Office', 'Canon'});
    expect(reloaded.defaultNetworkPrinter!.name, 'Canon');

    await s.forgetPrinter(s.savedPrinters.firstWhere((p) => p.uuid == 'b'));
    expect(s.savedPrinters.single.name, 'Office');
    expect(s.defaultNetworkPrinter!.name, 'Office', reason: 'default moves to a remaining printer');
    await s.forgetPrinter(s.savedPrinters.single);
    expect(s.defaultNetworkPrinter, isNull);
    expect((await AppStore.open()).savedPrinters, isEmpty);
    expect(notified, greaterThan(5));
  });

  test('broken stored data is ignored', () async {
    SharedPreferences.setMockInitialValues({
      'savedPrinters': '{not json',
      'driverOverrides': '[1,2',
      'recent': 'nope',
      'paper': 'tabloid',
      'appearance': 'purple',
    });
    final s = await AppStore.open();
    expect(s.savedPrinters, isEmpty);
    expect(s.driverOverrides, isEmpty);
    expect(s.recent, isEmpty);
    expect(s.paper, PaperSize.a4);
    expect(s.appearance, AppearanceMode.system);
  });

  test('recent jobs: newest first, capped at 30, pages printed today', () async {
    final s = await AppStore.open();
    final now = DateTime.now();
    await s.addRecent(
      RecentJob(title: 'old', kind: SourceKind.pdf, pages: 9, time: now.subtract(const Duration(days: 2)), ok: true),
    );
    await s.addRecent(RecentJob(title: 'failed', kind: SourceKind.photo, pages: 4, time: now, ok: false));
    await s.addRecent(RecentJob(title: 'note', kind: SourceKind.note, pages: 2, time: now, ok: true));
    expect(s.recent.first.title, 'note');
    expect(s.printedToday, 2);

    for (var i = 0; i < 40; i++) {
      await s.addRecent(RecentJob(title: 'j$i', kind: SourceKind.scan, pages: 1, time: now, ok: true));
    }
    expect(s.recent, hasLength(30));
    final r = await AppStore.open();
    expect(r.recent.first.title, 'j39');
    expect(r.recent.first.kind, SourceKind.scan);

    await r.clearRecent();
    expect((await AppStore.open()).recent, isEmpty);
  });
}
