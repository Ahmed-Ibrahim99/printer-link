// The Dart side of the Android plugins (method / event channels) and the
// simulated printer used on emulators.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:printlink/net/discovery.dart';
import 'package:printlink/printer/fake_usb_printer.dart';
import 'package:printlink/printer/printer_controller.dart';
import 'package:printlink/printer/usb_printer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// Answers [channel] method calls with [handler]; records the calls.
  List<MethodCall> mockMethods(String channel, Object? Function(MethodCall c) handler) {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(MethodChannel(channel), (c) async {
      calls.add(c);
      return handler(c);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(MethodChannel(channel), null));
    return calls;
  }

  /// Makes [channel] emit [events] when listened to; returns listen arguments.
  List<Object?> mockEvents(String channel, List<Object?> events) {
    final args = <Object?>[];
    messenger.setMockStreamHandler(
      EventChannel(channel),
      MockStreamHandler.inline(
        onListen: (a, sink) {
          args.add(a);
          for (final e in events) {
            sink.success(e);
          }
        },
      ),
    );
    addTearDown(() => messenger.setMockStreamHandler(EventChannel(channel), null));
    return args;
  }

  const device = {
    'name': '/dev/bus/usb/001/004',
    'vendorId': 0x04a9,
    'productId': 0x172b,
    'manufacturer': 'Canon',
    'product': 'MP140 series',
    'hasPermission': true,
    'isPrinter': true,
    'hasMassStorage': false,
    'hasScanner': true,
    'hasIppUsb': false,
  };

  group('USB channel', () {
    test('methods and their arguments', () async {
      final calls = mockMethods(
        'printlink/usb',
        (c) => switch (c.method) {
          'listDevices' => [device],
          'requestPermission' => true,
          'open' => {'ipp': false, 'bidirectional': true},
          'readHttpResponse' => {
            'status': 200,
            'body': Uint8List.fromList([1, 2]),
            'head': 'HTTP/1.1 200 OK',
          },
          'scannerOpen' => {'ok': true},
          'scannerWrite' || 'write' => (c.arguments as Map)['data'].length,
          'scannerRead' => Uint8List.fromList([6, 6]),
          'getDeviceId' => 'MFG:Canon;MDL:MP140;',
          'getPortStatus' => 0x18,
          'softReset' || 'ejectSmartInstall' => true,
          _ => null,
        },
      );
      final api = ChannelUsbPrinterApi();
      final list = await api.listDevices();
      expect(list.single.isCanon, isTrue);
      expect(list.single.hasScanner, isTrue);
      expect(list.single.vidPid, '04A9:172B');
      expect(list.single.label, 'MP140 series');
      expect(await api.requestPermission('/dev/x'), isTrue);
      expect((await api.open('/dev/x', mode: 'ipp'))['bidirectional'], isTrue);
      final (status, body, head) = await api.readHttpResponse(timeoutMs: 5);
      expect(status, 200);
      expect(body, [1, 2]);
      expect(head, 'HTTP/1.1 200 OK');
      expect(await api.scannerOpen('/dev/x'), {'ok': true});
      expect(await api.scannerWrite(Uint8List(3)), 3);
      expect(await api.scannerRead(64, interrupt: true), [6, 6]);
      await api.scannerClose();
      expect(await api.getDeviceId(), 'MFG:Canon;MDL:MP140;');
      expect(await api.getPortStatus(), 0x18);
      expect(await api.softReset(), isTrue);
      expect(await api.write(Uint8List(5)), 5);
      await api.cancelWrite();
      expect(await api.ejectSmartInstall('/dev/x'), isTrue);
      await api.close();
      expect(calls.map((c) => c.method), [
        'listDevices',
        'requestPermission',
        'open',
        'readHttpResponse',
        'scannerOpen',
        'scannerWrite',
        'scannerRead',
        'scannerClose',
        'getDeviceId',
        'getPortStatus',
        'softReset',
        'write',
        'cancelWrite',
        'ejectSmartInstall',
        'close',
      ]);
      expect(calls[2].arguments, {'name': '/dev/x', 'mode': 'ipp'});
      expect(calls[6].arguments, {'max': 64, 'timeoutMs': 1000, 'interrupt': true});
    });

    test('write errors become UsbWriteException with the bytes written', () async {
      mockMethods('printlink/usb', (c) => throw PlatformException(code: 'TIMEOUT', message: 'stalled', details: 4096));
      final api = ChannelUsbPrinterApi();
      await expectLater(
        api.write(Uint8List(10)),
        throwsA(
          isA<UsbWriteException>()
              .having((e) => e.code, 'code', 'TIMEOUT')
              .having((e) => e.written, 'written', 4096)
              .having((e) => e.toString(), 'text', contains('stalled')),
        ),
      );
      await expectLater(api.scannerWrite(Uint8List(1)), throwsA(isA<UsbWriteException>()));
    });

    test('null answers fall back to safe defaults', () async {
      mockMethods('printlink/usb', (c) => null);
      final api = ChannelUsbPrinterApi();
      expect(await api.listDevices(), isEmpty);
      expect(await api.requestPermission('x'), isFalse);
      expect(await api.open('x'), isEmpty);
      expect((await api.readHttpResponse()).$1, 0);
      expect(await api.scannerRead(1), isEmpty);
      expect(await api.write(Uint8List(1)), 0);
      expect(await api.softReset(), isFalse);
    });

    test('events: attach, detach, permission, status text', () async {
      mockEvents('printlink/usb_events', [
        {'type': 'attached', 'device': device},
        {'type': 'permission', 'name': '/dev/a', 'granted': true},
        {'type': 'status', 'text': '@PJL USTATUS DEVICE'},
        {'type': 'detached', 'name': '/dev/a'},
      ]);
      final events = await ChannelUsbPrinterApi().events.take(4).toList();
      expect((events[0] as UsbAttached).device.product, 'MP140 series');
      expect((events[1] as UsbPermission).granted, isTrue);
      expect((events[2] as UsbStatusText).text, contains('USTATUS'));
      expect((events[3] as UsbDetached).name, '/dev/a');
    });
  });

  group('network channel', () {
    test('Wi-Fi state, prefer Wi-Fi and settings', () async {
      final calls = mockMethods(
        'printlink/net',
        (c) => switch (c.method) {
          'wifiState' => {'connected': true, 'ip': '192.168.1.20', 'prefix': 24, 'internet': false},
          _ => true,
        },
      );
      final p = ChannelNetPlatform();
      final w = await p.wifiState();
      expect(w.connected, isTrue);
      expect(w.ip, '192.168.1.20');
      expect(w.hasInternet, isFalse);
      await p.preferWifi(false);
      await p.openWifiSettings();
      expect(calls.map((c) => c.method), ['wifiState', 'preferWifi', 'openWifiSettings']);
      expect(calls[1].arguments, {'on': false});
    });

    test('failures do not crash discovery', () async {
      mockMethods('printlink/net', (c) => throw PlatformException(code: 'NET_ERROR'));
      final p = ChannelNetPlatform();
      expect((await p.wifiState()).connected, isFalse);
      await p.preferWifi(true);
      await p.openWifiSettings();
    });

    test('browse maps DNS-SD records and drops errors', () async {
      final args = mockEvents('printlink/net_events', [
        {'type': 'error', 'message': 'x'},
        {
          'serviceType': '_ipp._tcp',
          'name': 'HP',
          'host': '10.0.0.3',
          'port': 631,
          'txt': {'RP': 'ipp/print', 'ty': 'HP OfficeJet'},
        },
      ]);
      final r = await ChannelNetPlatform().browse(['_ipp._tcp']).first;
      expect(r.type, '_ipp._tcp');
      expect(r.host, '10.0.0.3');
      expect(r.txt, {'rp': 'ipp/print', 'ty': 'HP OfficeJet'});
      expect(args.single, {
        'types': ['_ipp._tcp'],
      });
    });
  });

  group('simulated printer (emulator builds)', () {
    late Directory docs;
    setUp(() {
      docs = Directory.systemTemp.createTempSync('printlink_fake');
      mockMethods('plugins.flutter.io/path_provider', (c) => docs.path);
    });
    tearDown(() => docs.deleteSync(recursive: true));

    test('connects like a P1102 and saves every job to a file', () async {
      final api = FakeUsbPrinterApi(bytesPerSecond: 1 << 30);
      final p = PrinterController(api);
      await p.start();
      expect(p.state, ConnState.ready);
      expect(p.displayName, 'HP LaserJet P1102');
      expect(p.driver.id, 'zjs');
      final status = <String>[];
      final sub = api.events.listen((e) {
        if (e is UsbStatusText) status.add(e.text);
      });
      await api.write(Uint8List.fromList('job data'.codeUnits));
      await api.write(Uint8List.fromList('@PJL EOJ\n\x1b%-12345X'.codeUnits));
      await Future<void>.delayed(Duration.zero);
      final job = File('${docs.path}/fake_printer/job_1.zjs');
      expect(job.readAsStringSync(), startsWith('job data@PJL EOJ'));
      expect(status.last, contains('Ready'));
      expect(await api.getPortStatus(), 0x18);
      expect(await api.softReset(), isTrue);
      expect(await api.ejectSmartInstall('x'), isFalse);
      await expectLater(api.readHttpResponse(), throwsStateError);
      await expectLater(api.scannerOpen('x'), throwsStateError);
      await expectLater(api.scannerWrite(Uint8List(1)), throwsStateError);
      expect(await api.scannerRead(1), isEmpty);
      await api.scannerClose();
      await sub.cancel();
      p.dispose();
    });

    test('cancel and unplug', () async {
      final api = FakeUsbPrinterApi(bytesPerSecond: 1000);
      expect(await api.requestPermission('x'), isTrue);
      await api.open('x');
      final w = api.write(Uint8List(500));
      await api.cancelWrite();
      await expectLater(w, throwsA(isA<UsbWriteException>().having((e) => e.code, 'code', 'CANCELLED')));
      await api.close();
      await expectLater(api.write(Uint8List(1)), throwsA(isA<UsbWriteException>()));
      api.attached = false;
      expect(await api.listDevices(), isEmpty);
    });
  });
}
