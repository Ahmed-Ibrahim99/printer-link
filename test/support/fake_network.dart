import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:printlink/net/discovery.dart';
import 'package:printlink/printer/ipp.dart';

/// Splits an IPP message into (operation/status, request id, attributes by
/// group, offset of the document data that follows).
(int, int, Map<int, Map<String, List<Object>>>, int) parseIpp(Uint8List data) {
  final bd = ByteData.sublistView(data);
  final op = bd.getUint16(2);
  final id = bd.getUint32(4);
  final groups = <int, Map<String, List<Object>>>{};
  var p = 8;
  Map<String, List<Object>>? cur;
  String? last;
  while (p < data.length) {
    final tag = data[p++];
    if (tag == IppTag.endOfAttributes) break;
    if (tag < 0x10) {
      cur = groups.putIfAbsent(tag, () => {});
      continue;
    }
    final nl = bd.getUint16(p);
    p += 2;
    final name = nl > 0 ? utf8.decode(data.sublist(p, p + nl)) : last!;
    p += nl;
    final vl = bd.getUint16(p);
    p += 2;
    final raw = data.sublist(p, p + vl);
    p += vl;
    final Object v = switch (tag) {
      IppTag.integer || IppTag.enumValue => ByteData.sublistView(raw).getInt32(0),
      IppTag.boolean => raw[0] != 0,
      _ => utf8.decode(raw),
    };
    (cur![name] ??= []).add(v);
    last = name;
  }
  return (op, id, groups, p);
}

/// A received IPP Print-Job.
class FakeJob {
  FakeJob(this.attributes, this.document);
  final Map<int, Map<String, List<Object>>> attributes;
  final Uint8List document;
  Object? op(String name) => attributes[IppTag.operationAttributes]?[name]?.first;
  Object? job(String name) => attributes[IppTag.jobAttributes]?[name]?.first;
}

/// An IPP Everywhere / AirPrint printer on 127.0.0.1.
class FakeIppPrinter {
  FakeIppPrinter({
    this.formats = const ['application/octet-stream', 'image/pwg-raster', 'image/jpeg'],
    this.model = 'HP OfficeJet Pro 8020 series',
    this.color = true,
    this.duplex = true,
    this.path = '/ipp/print',
    this.urf = const [],
    this.reasons = const ['none'],
    this.uuid = 'urn:uuid:1d1e0000-0000-1000-8000-00aabbccddee',
  });

  final List<String> formats;
  final String model;
  final bool color;
  final bool duplex;
  final String path;
  final List<String> urf;
  List<String> reasons;
  final String uuid;
  final jobs = <FakeJob>[];
  final printerUris = <String>[];
  late HttpServer _server;

  int get port => _server.port;

  Future<FakeIppPrinter> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
    return this;
  }

  Future<void> stop() => _server.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    final body = BytesBuilder();
    await for (final c in req) {
      body.add(c);
    }
    final data = body.takeBytes();
    if (req.method != 'POST' || req.uri.path != path || req.headers.contentType?.mimeType != 'application/ipp') {
      req.response.statusCode = 404;
      await req.response.close();
      return;
    }
    final (op, id, groups, docAt) = parseIpp(data);
    printerUris.add('${groups[IppTag.operationAttributes]?['printer-uri']?.first}');
    final r = IppRequest(0x0000, id);
    r.add(IppTag.operationAttributes, IppTag.charset, 'attributes-charset', 'utf-8');
    r.add(IppTag.operationAttributes, IppTag.naturalLanguage, 'attributes-natural-language', 'en');
    if (op == IppOp.getPrinterAttributes) {
      final g = IppTag.printerAttributes;
      r.add(g, IppTag.mimeMediaType, 'document-format-supported', <Object>[...formats]);
      r.add(g, IppTag.boolean, 'color-supported', color);
      r.add(g, IppTag.textWithoutLanguage, 'printer-make-and-model', model);
      r.add(g, IppTag.nameWithoutLanguage, 'printer-name', 'Office');
      r.add(g, IppTag.textWithoutLanguage, 'printer-location', '2nd floor');
      r.add(g, IppTag.uri, 'printer-uuid', uuid);
      r.add(g, IppTag.enumValue, 'printer-state', 3);
      r.add(g, IppTag.keyword, 'printer-state-reasons', <Object>[...reasons]);
      r.add(g, IppTag.keyword, 'sides-supported',
          <Object>['one-sided', if (duplex) 'two-sided-long-edge', if (duplex) 'two-sided-short-edge']);
      if (urf.isNotEmpty) r.add(g, IppTag.keyword, 'urf-supported', <Object>[...urf]);
      r.add(g, IppTag.nameWithoutLanguage, 'marker-names', <Object>['Black', 'Cyan']);
      r.add(g, IppTag.integer, 'marker-levels', <Object>[70, 12]);
    } else if (op == IppOp.printJob) {
      jobs.add(FakeJob(groups, Uint8List.sublistView(data, docAt)));
      r.add(IppTag.jobAttributes, IppTag.integer, 'job-id', jobs.length);
    }
    req.response.headers.contentType = ContentType('application', 'ipp');
    req.response.add(r.encode());
    await req.response.close();
  }
}

/// An AppSocket / JetDirect printer (port 9100) on 127.0.0.1.
class FakeRawPrinter {
  late ServerSocket _server;
  final jobs = <Uint8List>[];
  int get port => _server.port;

  Future<FakeRawPrinter> start() async {
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((s) {
      final b = BytesBuilder();
      s.listen(b.add, onDone: () {
        final bytes = b.takeBytes();
        if (bytes.isNotEmpty) jobs.add(bytes);
        s.destroy();
      });
    });
    return this;
  }

  Future<void> stop() => _server.close();
}

/// An eSCL (AirScan) scanner on 127.0.0.1.
class FakeEsclScanner {
  FakeEsclScanner({this.feederPages = 3, this.busyFirst = 0});

  int feederPages;
  int busyFirst;
  final settings = <String>[];
  int deletes = 0;
  late HttpServer _server;
  late final Uint8List jpeg = img.encodeJpg(img.Image(width: 40, height: 56)..clear(img.ColorRgb8(250, 250, 250)));
  bool _feederJob = false;
  int _sent = 0;

  int get port => _server.port;

  Future<FakeEsclScanner> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
    return this;
  }

  Future<void> stop() => _server.close(force: true);

  static const caps = '''<?xml version="1.0" encoding="UTF-8"?>
<scan:ScannerCapabilities xmlns:scan="http://schemas.hp.com/imaging/escl/2011/05/03" xmlns:pwg="http://www.pwg.org/schemas/2010/12/sm">
<pwg:Version>2.63</pwg:Version><pwg:MakeAndModel>HP OfficeJet Pro 8020 series</pwg:MakeAndModel>
<scan:Platen><scan:PlatenInputCaps><scan:MinWidth>8</scan:MinWidth><scan:MaxWidth>2550</scan:MaxWidth><scan:MaxHeight>3508</scan:MaxHeight>
<scan:SettingProfiles><scan:SettingProfile><scan:ColorModes><scan:ColorMode>BlackAndWhite1</scan:ColorMode><scan:ColorMode>Grayscale8</scan:ColorMode><scan:ColorMode>RGB24</scan:ColorMode></scan:ColorModes>
<scan:DocumentFormats><pwg:DocumentFormat>image/jpeg</pwg:DocumentFormat><pwg:DocumentFormat>application/pdf</pwg:DocumentFormat></scan:DocumentFormats>
<scan:SupportedResolutions><scan:DiscreteResolutions>
<scan:DiscreteResolution><scan:XResolution>75</scan:XResolution><scan:YResolution>75</scan:YResolution></scan:DiscreteResolution>
<scan:DiscreteResolution><scan:XResolution>200</scan:XResolution><scan:YResolution>200</scan:YResolution></scan:DiscreteResolution>
<scan:DiscreteResolution><scan:XResolution>300</scan:XResolution><scan:YResolution>300</scan:YResolution></scan:DiscreteResolution>
<scan:DiscreteResolution><scan:XResolution>600</scan:XResolution><scan:YResolution>600</scan:YResolution></scan:DiscreteResolution>
</scan:DiscreteResolutions></scan:SupportedResolutions></scan:SettingProfile></scan:SettingProfiles></scan:PlatenInputCaps></scan:Platen>
<scan:Adf><scan:AdfSimplexInputCaps><scan:MaxWidth>2550</scan:MaxWidth><scan:MaxHeight>4200</scan:MaxHeight></scan:AdfSimplexInputCaps>
<scan:AdfDuplexInputCaps><scan:MaxWidth>2550</scan:MaxWidth></scan:AdfDuplexInputCaps></scan:Adf>
</scan:ScannerCapabilities>''';

  Future<void> _handle(HttpRequest req) async {
    final body = await utf8.decoder.bind(req).join();
    final res = req.response;
    final p = req.uri.path;
    if (req.method == 'GET' && p == '/eSCL/ScannerCapabilities') {
      res.headers.contentType = ContentType('text', 'xml');
      res.write(caps);
    } else if (req.method == 'GET' && p == '/eSCL/ScannerStatus') {
      res.write('<scan:ScannerStatus xmlns:scan="x" xmlns:pwg="y"><pwg:State>Idle</pwg:State>'
          '<scan:AdfState>${feederPages > 0 ? 'ScannerAdfLoaded' : 'ScannerAdfEmpty'}</scan:AdfState></scan:ScannerStatus>');
    } else if (req.method == 'POST' && p == '/eSCL/ScanJobs') {
      settings.add(body);
      _feederJob = body.contains('<pwg:InputSource>Feeder</pwg:InputSource>');
      if (busyFirst > 0) {
        busyFirst--;
        res.statusCode = 503;
      } else if (_feederJob && feederPages == 0) {
        res.statusCode = 409;
      } else {
        _sent = 0;
        res.statusCode = 201;
        res.headers.set('Location', 'http://127.0.0.1:$port/eSCL/ScanJobs/42');
      }
    } else if (req.method == 'GET' && p == '/eSCL/ScanJobs/42/NextDocument') {
      final limit = _feederJob ? feederPages : 1;
      if (_sent < limit) {
        _sent++;
        res.headers.contentType = ContentType('image', 'jpeg');
        res.add(jpeg);
      } else {
        res.statusCode = 404;
      }
    } else if (req.method == 'DELETE') {
      deletes++;
    } else {
      res.statusCode = 404;
    }
    await res.close();
  }
}

/// Network platform without Android: emits the given DNS-SD records.
class FakeNetPlatform implements NetPlatform {
  FakeNetPlatform({this.records = const [], this.wifi = const WifiState(connected: true, ip: '127.0.0.1')});
  List<ServiceRecord> records;
  WifiState wifi;
  int preferCalls = 0;
  int settingsOpened = 0;

  @override
  Stream<ServiceRecord> browse(List<String> types) => Stream.fromIterable(records);

  @override
  Future<WifiState> wifiState() async => wifi;

  @override
  Future<void> preferWifi(bool on) async => preferCalls++;

  @override
  Future<void> openWifiSettings() async => settingsOpened++;
}
