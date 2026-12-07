// Discovery, IPP-over-USB (printing and eSCL scanning through the cable) and
// the printer controller's network edge cases.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:printlink/net/discovery.dart';
import 'package:printlink/net/http_transport.dart';
import 'package:printlink/net/ipp_client.dart';
import 'package:printlink/net/network_printer.dart';
import 'package:printlink/print/page_encoder.dart';
import 'package:printlink/print/print_job.dart';
import 'package:printlink/print/print_settings.dart';
import 'package:printlink/print/print_source.dart';
import 'package:printlink/printer/printer_controller.dart';

import 'support/fake_network.dart';
import 'support/memory_printer.dart';

Future<int> freePort() async {
  final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final p = s.port;
  await s.close();
  return p;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => HttpOverrides.global = null);

  group('IPP over USB', () {
    test('driverless USB printer: Apple raster over the IPP channel, eSCL scanner found', () async {
      final api = IppUsbPrinter();
      final p = PrinterController(api);
      await p.start();
      expect(p.state, ConnState.ready, reason: p.error);
      expect(p.driver.id, 'ipp');
      expect(p.ippChannel, isTrue);
      expect(p.ipp!.makeModel, 'HP Smart Tank 580-590');
      expect(p.ipp!.bestFormat, 'image/pwg-raster');
      expect(p.canScan, isTrue, reason: 'eSCL answered over USB');
      expect(p.canScanPixma, isFalse);
      expect(p.connectionLabel, 'USB · 03F0:5C2A');

      final job = PrintJob(
        source: TestPageSource(printerName: 'Smart Tank'),
        settings: const PrintSettings(color: true),
        printer: p,
        encoder: (r) async => encodePageSync(r),
      );
      await job.run();
      expect(job.phase, JobPhase.done, reason: job.message);
      final j = api.jobs.single;
      expect(j.op('printer-uri'), 'ipp://localhost/ipp/print');
      expect(j.op('document-format'), 'image/pwg-raster');
      expect(String.fromCharCodes(j.document.sublist(0, 4)), 'RaS2');

      final sc = p.escl!.scanner();
      final pages = await p.runJob(() async => sc.scan(caps: await sc.capabilities(), color: true));
      expect(pages.single.sublist(0, 2), [0xff, 0xd8]); // JPEG
      expect(api.scanSettings.single, contains('<pwg:InputSource>Platen</pwg:InputSource>'));
      expect(api.requests, contains('GET /eSCL/ScanJobs/7/NextDocument HTTP/1.1'));
      p.dispose();
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('no scanner: printing only', () async {
      final p = PrinterController(IppUsbPrinter(withScanner: false));
      await p.start();
      expect(p.isReady, isTrue);
      expect(p.canScan, isFalse);
      p.dispose();
    });
  });

  group('discovery', () {
    test('subnet probe finds printers that do not advertise', () async {
      final ipp = await FakeIppPrinter().start();
      final raw = await FakeRawPrinter().start();
      final d = PrinterDiscovery(
        FakeNetPlatform(),
        ports: PrinterPorts(ipp: ipp.port, raw: raw.port),
      );
      final found = await d.probeSubnet('127.0.0.2', timeout: const Duration(milliseconds: 200)).toList();
      final me = found.singleWhere((p) => p.host == '127.0.0.1');
      expect(me.ippPort, ipp.port);
      expect(me.rawPort, raw.port);
      expect(me.name, 'Printer at 127.0.0.1');

      final named = await d.enrich(me);
      expect(named.name, 'HP OfficeJet Pro 8020 series', reason: 'named after its model');
      expect(named.uuid, '1d1e0000-0000-1000-8000-00aabbccddee');
      await ipp.stop();
      await raw.stop();
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('search runs DNS-SD and the subnet probe together', () async {
      final ipp = await FakeIppPrinter().start();
      final d = PrinterDiscovery(
        FakeNetPlatform(wifi: const WifiState(connected: true, ip: '127.0.0.2')),
        ports: PrinterPorts(ipp: ipp.port, raw: await freePort(), escl: const []),
      );
      final lists = await d.search(duration: const Duration(seconds: 5)).toList();
      expect(lists.last.single.host, '127.0.0.1');
      expect(lists.last.single.model, 'HP OfficeJet Pro 8020 series');
      await ipp.stop();
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('add by address: IPP with scanner, RAW only, nothing there', () async {
      final ipp = await FakeIppPrinter(path: '/ipp').start();
      final escl = await FakeEsclScanner().start();
      final raw = await FakeRawPrinter().start();
      final none = await freePort();

      var d = PrinterDiscovery(
        FakeNetPlatform(),
        ports: PrinterPorts(ipp: ipp.port, ipps: none, http: none, raw: none, escl: [(escl.port, false)]),
      );
      final a = await d.checkAddress('127.0.0.1', name: 'Office');
      expect(a, isNotNull);
      expect(a!.name, 'Office');
      expect(a.manual, isTrue);
      expect(a.ippPath, '/ipp');
      expect(a.model, 'HP OfficeJet Pro 8020 series');
      expect(a.esclPort, escl.port);

      d = PrinterDiscovery(
        FakeNetPlatform(),
        ports: PrinterPorts(ipp: none, ipps: none, raw: raw.port, escl: const []),
      );
      final b = await d.checkAddress('127.0.0.1', protocol: 'raw');
      expect(b!.rawPort, raw.port);
      expect(b.hasIpp, isFalse);
      expect(b.name, 'Printer at 127.0.0.1');

      d = PrinterDiscovery(
        FakeNetPlatform(),
        ports: PrinterPorts(ipp: none, ipps: none, http: none, raw: none, escl: const []),
      );
      expect(await d.checkAddress('127.0.0.1'), isNull);
      await ipp.stop();
      await escl.stop();
      await raw.stop();
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a raw-only device that also listens on 631 without IPP keeps RAW', () async {
      final notIpp = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      notIpp.listen((r) async {
        r.response.statusCode = 404;
        await r.response.close();
      });
      final d = PrinterDiscovery(FakeNetPlatform(), ports: const PrinterPorts(escl: []));
      final p = await d.enrich(NetworkPrinter(host: '127.0.0.1', name: 'X', ippPort: notIpp.port, rawPort: 9100));
      expect(p.hasIpp, isFalse);
      expect(p.rawPort, 9100);
      await notIpp.close(force: true);
    });
  });

  group('controller over the network', () {
    test('status polling: alerts, not responding, recovery', () async {
      final server = await FakeIppPrinter().start();
      final port = server.port;
      final p = PrinterController(MemoryPrinterApi(), netPlatform: FakeNetPlatform());
      expect(await p.connectNetwork(NetworkPrinter(host: '127.0.0.1', name: 'HP', ippPort: port)), isTrue);
      expect(p.hasAttention, isFalse);

      server.reasons = ['media-jam-error'];
      await p.pollNetwork();
      expect(p.hasAttention, isTrue);
      expect(p.statusText, contains('Paper jam'));

      await server.stop();
      await p.pollNetwork();
      expect(p.state, ConnState.ready, reason: 'one miss is tolerated');
      await p.pollNetwork();
      expect(p.state, ConnState.error);
      expect(p.statusText, 'Not responding');

      // the printer comes back on the same port
      final back = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      final again = FakeIppPrinter();
      back.listen(again.handleForTest);
      await p.pollNetwork();
      expect(p.state, ConnState.ready);
      await back.close(force: true);
      p.dispose();
    });

    test('manual language for a network printer, disconnect and USB-only abort', () async {
      final server = await FakeIppPrinter().start();
      final raw = await FakeRawPrinter().start();
      final np = NetworkPrinter(host: '127.0.0.1', name: 'HP', ippPort: server.port, rawPort: raw.port, manual: true);
      String? override;
      final p = PrinterController(
        MemoryPrinterApi(),
        netPlatform: FakeNetPlatform(),
        driverOverride: (k) {
          expect(k, startsWith('uuid:'), reason: 'keyed by the uuid the printer reported');
          return override;
        },
      );
      await p.connectNetwork(np);
      expect(p.driver.id, 'ipp');
      expect(p.displayName, 'HP', reason: 'user named it');

      override = 'ps';
      await p.applyDriverChoice();
      expect(p.driver.id, 'ps');
      expect(p.driverIsManual, isTrue);
      expect(p.detectedDriverId, 'ipp');

      await p.abort(); // no job running: harmless
      await p.disconnectNetwork();
      expect(p.isNetwork, isFalse);
      expect(p.state, ConnState.noDevice);
      p.dispose();
      await server.stop();
      await raw.stop();
    });

    test('raw printer that disappears before the job', () async {
      final raw = await FakeRawPrinter().start();
      final p = PrinterController(MemoryPrinterApi(), netPlatform: FakeNetPlatform());
      await p.connectNetwork(
        NetworkPrinter(
          host: '127.0.0.1',
          name: 'Brother',
          rawPort: raw.port,
          formats: const ['application/postscript'],
        ),
      );
      expect(p.driver.id, 'ps');
      await raw.stop();
      final job = PrintJob(
        source: TestPageSource(printerName: 'x'),
        settings: const PrintSettings(),
        printer: p,
        encoder: (r) async => encodePageSync(r),
      );
      await job.run();
      expect(job.phase, JobPhase.failed);
      expect(job.message, contains('same Wi‑Fi'));
      expect(p.state, ConnState.ready, reason: 'one failed job does not drop the printer');
      p.dispose();
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('printer with neither usable IPP format nor RAW is refused', () async {
      final server = await FakeIppPrinter(formats: ['application/pdf']).start();
      final p = PrinterController(MemoryPrinterApi(), netPlatform: FakeNetPlatform());
      expect(
        await p.connectNetwork(NetworkPrinter(host: '127.0.0.1', name: 'PDF only', ippPort: server.port)),
        isFalse,
      );
      expect(p.error, contains('accepts none of the formats'));
      p.dispose();
      await server.stop();
    });
  });

  group('HTTP transport', () {
    test('absolute Location URLs become paths', () {
      expect(pathOf('http://10.0.0.2:80/eSCL/ScanJobs/1'), '/eSCL/ScanJobs/1');
      expect(pathOf('https://h/x?y=1'), '/x?y=1');
      expect(pathOf('/eSCL'), '/eSCL');
      expect(pathOf('eSCL/x'), '/eSCL/x');
    });

    test('IPPS required, timeouts and IPv6 authority', () async {
      final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      s.listen((r) async {
        if (r.uri.path == '/slow') await Future<void>.delayed(const Duration(seconds: 2));
        r.response.statusCode = r.uri.path == '/slow' ? 200 : 426;
        await r.response.close();
      });
      final t = NetHttpTransport('127.0.0.1', s.port);
      await expectLater(
        IppClient(t).attributes(),
        throwsA(isA<IppHttpError>().having((e) => '$e', 'text', contains('IPPS'))),
      );
      await expectLater(
        t.request('GET', '/slow', timeout: const Duration(milliseconds: 200)),
        throwsA(isA<NetworkUnreachable>().having((e) => e.message, 'message', contains('in time'))),
      );
      t.abort();
      t.close();
      expect(NetHttpTransport('fe80::1', 631).authority, '[fe80::1]:631');
      await s.close(force: true);
    });
  });
}
