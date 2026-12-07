import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:printlink/print/page_composer.dart';
import 'package:printlink/print/page_encoder.dart';
import 'package:printlink/print/print_job.dart';
import 'package:printlink/print/print_settings.dart';
import 'package:printlink/print/print_source.dart';
import 'package:printlink/printer/device_id.dart';
import 'package:printlink/printer/mono_bitmap.dart';
import 'package:printlink/printer/pjl_status.dart';
import 'package:printlink/printer/printer_controller.dart';
import 'package:printlink/printer/usb_printer.dart';
import 'package:printlink/printer/zjs_writer.dart';

import 'printer_protocol_test.dart' show parseJob, bieFromPage;
import 'support/jbig_decoder.dart';
import 'support/memory_printer.dart';

/// Encoder that runs synchronously (isolates are not needed in tests).
Future<EncodedPage> syncEncoder(EncodeRequest r) async => encodePageSync(r);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('IEEE 1284 device id', () {
    test('parses an HP P1102 id', () {
      final id = DeviceId.parse(MemoryPrinterApi.p1102Id);
      expect(id.manufacturer, 'Hewlett-Packard');
      expect(id.model, 'HP LaserJet Professional P1102');
      expect(id.friendlyName, 'HP LaserJet P1102');
      expect(id.commandSets, ['ZJS', 'PJL']);
      expect(id.firmware, '20100902');
      expect(id.support, PrinterSupport.supported);
    });

    test('long key names and other models', () {
      final id = DeviceId.parse('MANUFACTURER:HP;MODEL:LaserJet P1102w;COMMAND SET:ZJS;');
      expect(id.support, PrinterSupport.supported);
      expect(DeviceId.parse('MFG:HP;MDL:LaserJet 1020;CMD:ZJS;').support, PrinterSupport.likely);
      expect(DeviceId.parse('MFG:Canon;MDL:LBP2900;CMD:CAPT;').support, PrinterSupport.unknown);
      expect(DeviceId.parse(null).friendlyName, 'USB printer');
    });

    test('port status bits', () {
      expect(const PortStatus(0x18).paperEmpty, isFalse);
      expect(const PortStatus(0x38).paperEmpty, isTrue);
      expect(const PortStatus(0x18).selected, isTrue);
    });
  });

  group('PJL status', () {
    test('ready', () {
      final s = PjlStatus.parse('@PJL USTATUS DEVICE\r\nCODE=10001\r\nDISPLAY="Ready"\r\nONLINE=TRUE\r\n')!;
      expect(s.kind, 'DEVICE');
      expect(s.code, 10001);
      expect(s.online, isTrue);
      expect(s.condition, PjlCondition.ready);
      expect(s.friendly, 'Ready');
    });

    test('paper out and jam', () {
      expect(
        PjlStatus.parse('@PJL USTATUS DEVICE\nCODE=41213\nDISPLAY="LOAD PAPER"\n')!.condition,
        PjlCondition.paperOut,
      );
      expect(PjlStatus.parse('@PJL USTATUS DEVICE\nCODE=42000\n')!.friendly, 'Paper jam');
      expect(PjlStatus.parse('garbage'), isNull);
    });
  });

  group('page ranges', () {
    test('valid', () {
      expect(parsePageRange('', 5), isNull);
      expect(parsePageRange('1-3, 5', 5), [0, 1, 2, 4]);
      expect(parsePageRange('2,2,1', 3), [0, 1]);
    });
    test('invalid', () {
      expect(() => parsePageRange('0', 5), throwsFormatException);
      expect(() => parsePageRange('4-2', 5), throwsFormatException);
      expect(() => parsePageRange('6', 5), throwsFormatException);
      expect(() => parsePageRange('a', 5), throwsFormatException);
    });
  });

  group('printer controller', () {
    test('connects automatically when a permitted printer is attached', () async {
      final api = MemoryPrinterApi(devices: [MemoryPrinterApi.p1102()], deviceId: MemoryPrinterApi.p1102Id);
      final c = PrinterController(api);
      await c.start();
      expect(c.state, ConnState.ready);
      expect(c.displayName, 'HP LaserJet P1102');
      expect(c.statusText, 'Ready');
      c.dispose();
    });

    test('asks for permission once and connects when granted', () async {
      final api = MemoryPrinterApi(
        devices: [MemoryPrinterApi.p1102(permission: false)],
        deviceId: MemoryPrinterApi.p1102Id,
      );
      final c = PrinterController(api);
      await c.start();
      expect(api.permissionRequests, hasLength(1));
      expect(c.state, ConnState.ready);
      c.dispose();
    });

    test('stays waiting when permission is denied', () async {
      final api = MemoryPrinterApi(devices: [MemoryPrinterApi.p1102(permission: false)])..permissionAnswer = false;
      final c = PrinterController(api);
      await c.start();
      expect(c.state, ConnState.needsPermission);
      c.dispose();
    });

    test('no device, smart install and detach', () async {
      final api = MemoryPrinterApi();
      final c = PrinterController(api);
      await c.start();
      expect(c.state, ConnState.noDevice);

      api.devices = [
        UsbDeviceInfo(
          name: 'x',
          vendorId: 0x03f0,
          productId: 0x002a,
          hasPermission: true,
          isPrinter: false,
          hasMassStorage: true,
        ),
      ];
      await c.refresh();
      expect(c.state, ConnState.smartInstall);

      api.devices = [MemoryPrinterApi.p1102()];
      api.deviceId = MemoryPrinterApi.p1102Id;
      await c.refresh();
      expect(c.state, ConnState.ready);

      api.controller.add(UsbDetached(MemoryPrinterApi.p1102().name));
      await Future<void>.delayed(Duration.zero);
      expect(c.state, ConnState.noDevice);
      c.dispose();
    });

    test('PJL status from the back channel is shown', () async {
      final api = MemoryPrinterApi(devices: [MemoryPrinterApi.p1102()], deviceId: MemoryPrinterApi.p1102Id);
      final c = PrinterController(api);
      await c.start();
      api.controller.add(UsbStatusText('@PJL USTATUS DEVICE\r\nCODE=41213\r\nDISPLAY="LOAD PAPER"\r\n'));
      await Future<void>.delayed(Duration.zero);
      expect(c.statusText, 'Load paper');
      expect(c.hasAttention, isTrue);
      c.dispose();
    });
  });

  group('rendering + print job end to end', () {
    Future<PrinterController> readyPrinter(MemoryPrinterApi api) async {
      final c = PrinterController(api);
      await c.start();
      expect(c.isReady, isTrue);
      return c;
    }

    test('test page prints as a valid ZjStream job that decodes to the rendered page', () async {
      final api = MemoryPrinterApi(devices: [MemoryPrinterApi.p1102()], deviceId: MemoryPrinterApi.p1102Id);
      final printer = await readyPrinter(api);
      final src = TestPageSource(printerName: 'HP LaserJet P1102', details: {'Connection': 'USB'});
      final job = PrintJob(
        source: src,
        settings: const PrintSettings(paper: PaperSize.a4),
        printer: printer,
        encoder: syncEncoder,
      );
      await job.run();
      expect(job.phase, JobPhase.done, reason: job.message);
      expect(job.totalSheets, 1);
      expect(printer.state, ConnState.ready);

      final parsed = parseJob(api.received.toBytes());
      expect(parsed.pjlTail, contains('@PJL EOJ'));
      final pages = parsed.chunks.where((c) => c.type == ZjType.startPage).toList();
      expect(pages, hasLength(1));
      expect(pages.first.itemMap[ZjItem.rasterX], 4960);
      expect(pages.first.itemMap[ZjItem.rasterY], 7016);
      final img = decodeBie(_trimBie(bieFromPage(parsed.chunks)));
      expect(img.width, 4992);
      expect(img.height, 7016);
      final coverage = img.countBlack() / (4960 * 7016);
      // a real page: has ink, but is mostly white
      expect(coverage, inInclusiveRange(0.01, 0.35));
      // nothing printed in the right padding
      for (var y = 0; y < img.height; y += 97) {
        for (var x = 4960; x < 4992; x++) {
          expect(img.get(x, y), isFalse);
        }
      }
      printer.dispose();
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('multiple copies and toner saver', () async {
      final api = MemoryPrinterApi(devices: [MemoryPrinterApi.p1102()], deviceId: MemoryPrinterApi.p1102Id);
      final printer = await readyPrinter(api);
      final note = TextNoteSource(noteTitle: 'Shopping', body: 'Milk\nEggs\nPaper');
      final job = PrintJob(
        source: note,
        settings: const PrintSettings(paper: PaperSize.letter, copies: 2, tonerSave: true),
        printer: printer,
        encoder: syncEncoder,
      );
      await job.run();
      expect(job.phase, JobPhase.done, reason: job.message);
      final parsed = parseJob(api.received.toBytes());
      expect(parsed.pjlHead, contains('ECONOMODE=ON'));
      final pages = parsed.chunks.where((c) => c.type == ZjType.startPage).toList();
      expect(pages, hasLength(2));
      expect(pages.first.itemMap[ZjItem.dmPaper], 1);
      expect(pages.first.itemMap[ZjItem.economode], 1);
      printer.dispose();
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('long notes paginate and every page is sent', () async {
      final api = MemoryPrinterApi(devices: [MemoryPrinterApi.p1102()], deviceId: MemoryPrinterApi.p1102Id);
      final printer = await readyPrinter(api);
      final body = List.generate(160, (i) => 'Line ${i + 1}: the quick brown fox jumps over the lazy dog.').join('\n');
      final note = TextNoteSource(noteTitle: 'Long', body: body);
      const s = PrintSettings();
      note.prepare(s);
      expect(note.pageCount, greaterThan(1));
      final job = PrintJob(source: note, settings: s, printer: printer, encoder: syncEncoder);
      await job.run();
      expect(job.phase, JobPhase.done, reason: job.message);
      final parsed = parseJob(api.received.toBytes());
      expect(parsed.chunks.where((c) => c.type == ZjType.startPage).length, note.pageCount);
      printer.dispose();
    }, timeout: const Timeout(Duration(minutes: 4)));

    test('a stalled printer fails the job with a helpful message and resets', () async {
      final api = MemoryPrinterApi(
        devices: [MemoryPrinterApi.p1102()],
        deviceId: MemoryPrinterApi.p1102Id,
        failAfterBytes: 5000,
      );
      final printer = await readyPrinter(api);
      final job = PrintJob(
        source: TestPageSource(printerName: 'P1102'),
        settings: const PrintSettings(),
        printer: printer,
        encoder: syncEncoder,
      );
      await job.run();
      expect(job.phase, JobPhase.failed);
      expect(job.message, contains('stopped accepting data'));
      expect(api.resets, 1);
      expect(printer.state, ConnState.ready);
      printer.dispose();
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('printing while disconnected is refused', () async {
      final api = MemoryPrinterApi();
      final printer = PrinterController(api);
      await printer.start();
      final job = PrintJob(
        source: TestPageSource(printerName: 'P1102'),
        settings: const PrintSettings(),
        printer: printer,
        encoder: syncEncoder,
      );
      await job.run();
      expect(job.phase, JobPhase.failed);
      expect(api.received.length, 0);
      printer.dispose();
    });

    test('landscape content is rotated onto the portrait sheet', () async {
      final src = _BoxSource(const Size(300, 200));
      const s = PrintSettings(paper: PaperSize.a4);
      expect(PageComposer.rotated(src, 0, s), isTrue);
      expect(PageComposer.rotated(src, 0, s.copyWith(orientation: PageOrientation.portrait)), isFalse);
      final img = await const PageComposer().render(src, 0, s, 30);
      expect(img.width, (210 * 30 / 25.4).round());
      expect(img.height, (297 * 30 / 25.4).round());
      img.dispose();
    });
  });

  group('greyscale conversion', () {
    test('rgba to grey and level stretch', () {
      final rgba = Uint8List.fromList([255, 255, 255, 255, 0, 0, 0, 255, 255, 0, 0, 255, 10, 10, 10, 0]);
      final g = rgbaToGray(rgba, 4, 1);
      expect(g[0], 255);
      expect(g[1], 0);
      expect(g[2], inInclusiveRange(70, 80));
      expect(g[3], 255); // transparent over white

      final scan = Uint8List(1000);
      for (var i = 0; i < 1000; i++) {
        scan[i] = i < 100 ? 40 : 190; // dark text on grey paper
      }
      stretchLevels(scan);
      expect(scan[500], 255);
      expect(scan[10], 0);
    });

    test('halftone of rendered page keeps paper white', () {
      final gray = Uint8List(100 * 100)..fillRange(0, 100 * 100, 255);
      final m = halftonePage(gray: gray, srcWidth: 100, srcHeight: 100, pageWidth: 640, pageHeight: 640);
      expect(m.countBlack(), 0);
    });
  });
}

Uint8List _trimBie(Uint8List sent) {
  // remove the zero padding after the last SDNORM marker
  var end = sent.length;
  while (end > 22 && !(sent[end - 2] == 0xff && sent[end - 1] == 0x02)) {
    end--;
  }
  return Uint8List.sublistView(sent, 0, end);
}

class _BoxSource extends PrintSource {
  _BoxSource(this.size);
  final Size size;
  @override
  String get title => 'box';
  @override
  SourceKind get kind => SourceKind.photo;
  @override
  int get pageCount => 1;
  @override
  Size? contentSize(int index) => size;
  @override
  Future<void> drawContent(int index, Canvas canvas, Rect dst, double pixelsPerMm) async {
    canvas.drawRect(dst, Paint()..color = const Color(0xFF000000));
  }
}
