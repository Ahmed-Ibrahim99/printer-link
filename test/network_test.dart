import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:printlink/net/discovery.dart';
import 'package:printlink/net/http_transport.dart';
import 'package:printlink/net/ipp_client.dart';
import 'package:printlink/net/network_printer.dart';
import 'package:printlink/print/page_encoder.dart';
import 'package:printlink/print/print_job.dart';
import 'package:printlink/print/print_settings.dart';
import 'package:printlink/print/print_source.dart';
import 'package:printlink/printer/ipp.dart';
import 'package:printlink/printer/mono_bitmap.dart';
import 'package:printlink/printer/printer_controller.dart';
import 'package:printlink/scan/escl_scanner.dart';
import 'package:printlink/scan/pixma_scanner.dart' show ScanException;

import 'support/fake_network.dart';
import 'support/memory_printer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // flutter_test replaces HttpClient with a fake that always answers 400;
  // these tests talk to real servers on 127.0.0.1.
  setUp(() => HttpOverrides.global = null);

  group('DNS-SD records', () {
    test('IPP record with TXT keys', () {
      final p = NetworkPrinter.fromService(
        type: '_ipp._tcp.',
        instance: 'HP OfficeJet Pro 8020 [A1B2C3]',
        host: '192.168.1.34',
        port: 631,
        txt: {
          'rp': 'ipp/print',
          'ty': 'HP OfficeJet Pro 8020 series',
          'pdl': 'application/octet-stream,image/urf,image/pwg-raster,image/jpeg',
          'color': 'T',
          'duplex': 'T',
          'uuid': '1d1e0000-0000-1000-8000-00aabbccddee',
          'note': 'Office',
        },
      )!;
      expect(p.name, 'HP OfficeJet Pro 8020');
      expect(p.ippPort, 631);
      expect(p.ippPath, '/ipp/print');
      expect(p.ippTls, isFalse);
      expect(p.model, 'HP OfficeJet Pro 8020 series');
      expect(p.color, isTrue);
      expect(p.duplex, isTrue);
      expect(p.location, 'Office');
      expect(p.id, 'uuid:1d1e0000-0000-1000-8000-00aabbccddee');
      expect(p.ippUri, 'ipp://192.168.1.34:631/ipp/print');
      expect(p.protocolLabel, 'IPP Everywhere');
    });

    test('raw, eSCL and Wi-Fi Direct records; merging prefers plain IPP', () {
      final raw = NetworkPrinter.fromService(
        type: '_pdl-datastream._tcp',
        instance: 'Brother HL-L2350DW',
        host: '10.0.0.7',
        port: 9100,
        txt: {'pdl': 'application/vnd.hp-PCL'},
      )!;
      expect(raw.rawPort, 9100);
      expect(raw.hasIpp, isFalse);
      expect(raw.protocolLabel, 'RAW 9100');

      final scan = NetworkPrinter.fromService(
        type: '_uscan._tcp',
        instance: 'Canon G3010',
        host: '10.0.0.8',
        port: 80,
        txt: {'rs': 'eSCL'},
      )!;
      expect(scan.esclPort, 80);
      expect(scan.esclPath, '/eSCL');

      final ipps = NetworkPrinter.fromService(type: '_ipps._tcp', instance: 'X', host: '10.0.0.8', port: 443)!;
      final ipp = NetworkPrinter.fromService(type: '_ipp._tcp', instance: 'X', host: '10.0.0.8', port: 631)!;
      final m = ipps.merge(ipp).merge(scan);
      expect(m.ippPort, 631);
      expect(m.ippTls, isFalse);
      expect(m.esclPort, 80);

      final direct = NetworkPrinter.fromService(
        type: '_ipp._tcp',
        instance: 'DIRECT-6A-HP DeskJet 2700',
        host: '192.168.223.1',
        port: 631,
      )!;
      expect(direct.direct, isTrue);
      expect(NetworkPrinter.fromService(type: '_http._tcp', instance: 'x', host: 'h', port: 80), isNull);
    });

    test('JSON round trip', () {
      final p = NetworkPrinter(
        host: '10.0.4.20',
        name: 'Office printer',
        ippPort: 631,
        rawPort: 9100,
        esclPort: 80,
        manual: true,
        formats: const ['image/urf'],
        color: false,
        duplex: true,
        uuid: 'abc',
      );
      final q = NetworkPrinter.fromJson(p.toJson());
      expect(q.toJson(), p.toJson());
      expect(q.id, 'uuid:abc');
    });
  });

  group('IPP over the network', () {
    late FakeIppPrinter server;
    tearDown(() => server.stop());

    test('Get-Printer-Attributes, alerts and resolution choice', () async {
      server = await FakeIppPrinter(reasons: ['media-empty-error', 'marker-supply-low-warning']).start();
      final t = NetHttpTransport('127.0.0.1', server.port);
      final c = IppClient(t, path: '/ipp/print');
      final info = await c.attributes();
      expect(info.makeModel, 'HP OfficeJet Pro 8020 series');
      expect(info.bestFormat, 'image/pwg-raster');
      expect(info.colorSupported, isTrue);
      expect(info.duplexSupported, isTrue);
      expect(info.location, '2nd floor');
      expect(info.markers.map((m) => m.level), [70, 12]);
      expect(info.alerts.first.text, contains('Out of paper'));
      expect(info.alerts.first.severe, isTrue);
      expect(info.alerts.any((a) => !a.severe), isTrue);
      expect(server.printerUris.single, 'ipp://127.0.0.1:${server.port}/ipp/print');
      t.close();
    });

    test('probe finds a printer on another path', () async {
      server = await FakeIppPrinter(path: '/ipp').start();
      final t = NetHttpTransport('127.0.0.1', server.port);
      final hit = await IppClient.probe(t);
      expect(hit, isNotNull);
      expect(hit!.$1.path, '/ipp');
      t.close();
    });

    test('unreachable printer gives a clear error', () async {
      server = await FakeIppPrinter().start();
      final free = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = free.port;
      await free.close();
      final t = NetHttpTransport('127.0.0.1', port);
      await expectLater(IppClient(t).attributes(), throwsA(isA<NetworkUnreachable>()));
      t.close();
    });
  });

  group('Wi-Fi printing end to end', () {
    PrinterController controller({NetworkPrinter? fallback, MemoryPrinterApi? api}) =>
        PrinterController(api ?? MemoryPrinterApi(), netPlatform: FakeNetPlatform(), defaultNetwork: () => fallback);

    Future<PrintJob> printTestPage(PrinterController p, {PrintSettings s = const PrintSettings()}) async {
      final job = PrintJob(
        source: TestPageSource(printerName: p.displayName, details: {'Connection': p.connectionLabel}),
        settings: s,
        printer: p,
        encoder: (r) async => encodePageSync(r),
      );
      await job.run();
      return job;
    }

    test('IPP Everywhere printer: PWG raster, colour, 2-sided, correct printer-uri', () async {
      final server = await FakeIppPrinter().start();
      final p = controller();
      final np = NetworkPrinter(host: '127.0.0.1', name: 'Office', ippPort: server.port);
      expect(await p.connectNetwork(np), isTrue, reason: p.error);
      expect(p.isNetwork, isTrue);
      expect(p.state, ConnState.ready);
      expect(p.driver.id, 'ipp');
      expect(p.supportsColor, isTrue);
      expect(p.supportsDuplex, isTrue);
      expect(p.displayName, 'HP OfficeJet Pro 8020 series');
      expect(p.connectionLabel, 'Wi‑Fi · 127.0.0.1');
      expect(p.network!.uuid, '1d1e0000-0000-1000-8000-00aabbccddee');

      final job = await printTestPage(p, s: const PrintSettings(color: true, duplex: true));
      expect(job.phase, JobPhase.done, reason: job.message);
      final j = server.jobs.single;
      expect(j.op('document-format'), 'image/pwg-raster');
      expect(j.op('printer-uri'), 'ipp://127.0.0.1:${server.port}/ipp/print');
      expect(j.job('print-color-mode'), 'color');
      expect(j.job('sides'), 'two-sided-long-edge');
      expect(j.job('media'), 'iso_a4_210x297mm');
      expect(String.fromCharCodes(j.document.sublist(0, 4)), 'RaS2');
      p.dispose();
      await server.stop();
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('AirPrint-only printer gets Apple raster (URF) with the page count', () async {
      final server = await FakeIppPrinter(
        formats: ['image/urf', 'image/jpeg'],
        urf: ['W8', 'SRGB24', 'RS300-600'],
        duplex: false,
      ).start();
      final p = controller();
      expect(await p.connectNetwork(NetworkPrinter(host: '127.0.0.1', name: 'AirPrint', ippPort: server.port)), isTrue);
      expect(p.ipp!.bestFormat, 'image/urf');
      expect(p.ipp!.dpiFor('image/urf'), 300);
      final job = await printTestPage(p, s: const PrintSettings(color: false));
      expect(job.phase, JobPhase.done, reason: job.message);
      final doc = server.jobs.single.document;
      expect(String.fromCharCodes(doc.sublist(0, 7)), 'UNIRAST');
      expect(ByteData.sublistView(doc).getUint32(8), 1); // pages
      expect(doc[12], 8); // 8 bits per pixel (grey)
      expect(ByteData.sublistView(doc).getUint32(12 + 12), (210 / 25.4 * 300).round()); // width
      p.dispose();
      await server.stop();
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('RAW 9100 printer with PCL', () async {
      final raw = await FakeRawPrinter().start();
      final p = controller();
      final np = NetworkPrinter(
        host: '127.0.0.1',
        name: 'Brother HL-L2350DW',
        rawPort: raw.port,
        formats: const ['application/vnd.hp-pcl'],
      );
      expect(await p.connectNetwork(np), isTrue, reason: p.error);
      expect(p.driver.id, 'pcl');
      final job = await printTestPage(p, s: const PrintSettings(halftone: HalftoneMode.document));
      expect(job.phase, JobPhase.done, reason: job.message);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(raw.jobs, hasLength(1));
      final bytes = raw.jobs.single;
      expect(bytes.length, greaterThan(1000));
      expect(String.fromCharCodes(bytes.sublist(0, 2)), '\x1bE'); // PCL reset
      p.dispose();
      await raw.stop();
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('printer that is off: error, "Not responding"', () async {
      final free = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = free.port;
      await free.close();
      final p = controller();
      expect(await p.connectNetwork(NetworkPrinter(host: '127.0.0.1', name: 'Off', ippPort: port)), isFalse);
      expect(p.state, ConnState.error);
      expect(p.statusText, 'Not responding');
      expect(p.error, contains('refused'));
      p.dispose();
    });

    test('saved Wi-Fi printer is used without USB; a USB printer takes over', () async {
      final server = await FakeIppPrinter().start();
      final api = MemoryPrinterApi();
      final p = controller(
        api: api,
        fallback: NetworkPrinter(host: '127.0.0.1', name: 'Office', ippPort: server.port),
      );
      await p.start();
      expect(p.isNetwork, isTrue);
      expect(p.isReady, isTrue);

      api.devices = [MemoryPrinterApi.p1102()];
      api.deviceId = MemoryPrinterApi.p1102Id;
      await p.refresh();
      expect(p.isNetwork, isFalse);
      expect(p.isReady, isTrue);
      expect(p.driver.id, 'zjs');
      expect(p.displayName, 'HP LaserJet P1102');
      p.dispose();
      await server.stop();
    });

    test('scanner on the same device is detected', () async {
      final server = await FakeIppPrinter().start();
      final scanner = await FakeEsclScanner().start();
      final p = controller();
      await p.connectNetwork(
        NetworkPrinter(host: '127.0.0.1', name: 'MFP', ippPort: server.port, esclPort: scanner.port),
      );
      expect(p.canScan, isTrue);
      expect(p.canScanPixma, isFalse);
      final caps = await p.escl!.scanner().capabilities();
      expect(caps.hasFeeder, isTrue);
      p.dispose();
      await server.stop();
      await scanner.stop();
    });
  });

  group('eSCL scanning', () {
    late FakeEsclScanner server;
    late NetHttpTransport t;
    tearDown(() async {
      t.close();
      await server.stop();
    });

    test('capabilities', () async {
      server = await FakeEsclScanner().start();
      t = NetHttpTransport('127.0.0.1', server.port);
      final caps = await EsclScanner(t).capabilities();
      expect(caps.makeModel, 'HP OfficeJet Pro 8020 series');
      expect(caps.hasPlaten, isTrue);
      expect(caps.hasFeeder, isTrue);
      expect(caps.feederDuplex, isTrue);
      expect(caps.resolutions, [75, 200, 300, 600]);
      expect(caps.color, isTrue);
      expect(caps.formats, contains('image/jpeg'));
    });

    test('glass: one page, closest resolution, job deleted', () async {
      server = await FakeEsclScanner().start();
      t = NetHttpTransport('127.0.0.1', server.port);
      final sc = EsclScanner(t, sleep: (_) async {});
      final caps = await sc.capabilities();
      final pages = await sc.scan(caps: caps, dpi: 150, color: false);
      expect(pages, hasLength(1));
      expect(pages.single.sublist(0, 2), [0xFF, 0xD8]); // JPEG
      final s = server.settings.single;
      expect(s, contains('<pwg:InputSource>Platen</pwg:InputSource>'));
      expect(s, contains('<scan:XResolution>200</scan:XResolution>'));
      expect(s, contains('<scan:ColorMode>Grayscale8</scan:ColorMode>'));
      expect(s, contains('<pwg:Width>2480</pwg:Width>'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(server.deletes, 1);
    });

    test('feeder: all pages, 2-sided, waits while busy', () async {
      server = await FakeEsclScanner(feederPages: 3, busyFirst: 2).start();
      t = NetHttpTransport('127.0.0.1', server.port);
      final sc = EsclScanner(t, sleep: (_) async {});
      final caps = await sc.capabilities();
      final stages = <String>[];
      final pages = await sc.scan(
        caps: caps,
        source: ScanSource.feeder,
        duplex: true,
        color: true,
        onProgress: (_, s) => stages.add(s),
      );
      expect(pages, hasLength(3));
      expect(server.settings.last, contains('<scan:Duplex>true</scan:Duplex>'));
      expect(server.settings.last, contains('<scan:ColorMode>RGB24</scan:ColorMode>'));
      expect(stages, contains('Scanner busy, waiting'));
      expect(stages, contains('Scanning page 3'));
    });

    test('empty feeder gives a helpful message', () async {
      server = await FakeEsclScanner(feederPages: 0).start();
      t = NetHttpTransport('127.0.0.1', server.port);
      final sc = EsclScanner(t, sleep: (_) async {});
      final caps = await sc.capabilities();
      await expectLater(
        sc.scan(caps: caps, source: ScanSource.feeder),
        throwsA(isA<ScanException>().having((e) => e.message, 'message', contains('Feeder is empty'))),
      );
    });
  });

  group('discovery', () {
    test('DNS-SD records for one device merge into one printer with its scanner and model', () async {
      final server = await FakeIppPrinter().start();
      final scanner = await FakeEsclScanner().start();
      final platform = FakeNetPlatform(
        records: [
          ServiceRecord(
            type: '_ipp._tcp',
            instance: 'HP OfficeJet Pro 8020 [A1B2C3]',
            host: '127.0.0.1',
            port: server.port,
            txt: {'rp': 'ipp/print', 'pdl': 'image/pwg-raster'},
          ),
          ServiceRecord(
            type: '_uscan._tcp',
            instance: 'HP OfficeJet Pro 8020 [A1B2C3]',
            host: '127.0.0.1',
            port: scanner.port,
            txt: {'rs': 'eSCL'},
          ),
        ],
      );
      final d = PrinterDiscovery(platform, subnetProbe: false);
      final lists = await d.search(duration: const Duration(seconds: 4)).toList();
      final last = lists.last;
      expect(last, hasLength(1));
      final p = last.single;
      expect(p.ippPort, server.port);
      expect(p.esclPort, scanner.port);
      expect(p.model, 'HP OfficeJet Pro 8020 series');
      expect(p.color, isTrue);
      expect(p.duplex, isTrue);
      expect(platform.preferCalls, greaterThan(0));
      await server.stop();
      await scanner.stop();
    });

    test('private address check', () {
      expect(PrinterDiscovery.isPrivateIPv4('192.168.1.5'), isTrue);
      expect(PrinterDiscovery.isPrivateIPv4('10.1.2.3'), isTrue);
      expect(PrinterDiscovery.isPrivateIPv4('172.20.0.1'), isTrue);
      expect(PrinterDiscovery.isPrivateIPv4('8.8.8.8'), isFalse);
    });
  });

  test('HTTP over IPP-USB writes a proper request and parses headers', () async {
    final api = _HttpUsbApi();
    final t = UsbHttpTransport(api);
    final r = await t.request(
      'POST',
      '/eSCL/ScanJobs',
      headers: const {'Content-Type': 'text/xml'},
      body: [Uint8List.fromList('<x/>'.codeUnits)],
    );
    final sent = String.fromCharCodes(api.received.toBytes());
    expect(sent, startsWith('POST /eSCL/ScanJobs HTTP/1.1\r\nHost: localhost\r\n'));
    expect(sent, contains('Content-Length: 4\r\n'));
    expect(sent, endsWith('\r\n\r\n<x/>'));
    expect(r.status, 201);
    expect(r.header('location'), '/eSCL/ScanJobs/7');
  });

  test('IPP request carries the printer-uri it was given', () {
    final r = printJobRequest(3, jobName: 'x', format: 'image/urf', uri: 'ipp://10.0.0.2:631/ipp/print', duplex: true);
    final (_, _, groups, _) = parseIpp(r.encode());
    expect(groups[IppTag.operationAttributes]!['printer-uri']!.single, 'ipp://10.0.0.2:631/ipp/print');
    expect(groups[IppTag.jobAttributes]!['sides']!.single, 'two-sided-long-edge');
  });
}

class _HttpUsbApi extends MemoryPrinterApi {
  @override
  Future<(int, Uint8List, String)> readHttpResponse({int timeoutMs = 60000}) async =>
      (201, Uint8List(0), 'HTTP/1.1 201 Created\r\nLocation: /eSCL/ScanJobs/7\r\nContent-Length: 0');
}
