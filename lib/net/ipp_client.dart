import 'dart:typed_data';

import '../printer/ipp.dart';
import 'http_transport.dart';

/// The printer answered, but not with IPP.
class IppHttpError implements Exception {
  IppHttpError(this.status);
  final int status;
  @override
  String toString() =>
      status == 426 ? 'The printer only accepts secure (IPPS) connections' : 'Printer answered HTTP $status';
}

/// IPP over an [HttpTransport] (network or IPP-over-USB).
class IppClient {
  IppClient(this.http, {this.path = '/ipp/print', String? uri}) : uri = uri ?? 'ipp://${http.authority}$path';

  final HttpTransport http;
  final String path;

  /// printer-uri sent in every request.
  final String uri;
  int _id = 1;

  int nextId() => _id++;

  Future<IppResponse> send(
    Uint8List request, {
    List<Uint8List> document = const [],
    void Function(int sent, int total)? onProgress,
    Duration timeout = const Duration(seconds: 120),
  }) async {
    final reply = await http.request(
      'POST',
      path,
      headers: const {'Content-Type': 'application/ipp', 'Accept': 'application/ipp'},
      body: [request, ...document],
      onProgress: onProgress,
      timeout: timeout,
    );
    if (reply.status != 200) throw IppHttpError(reply.status);
    return IppResponse.decode(reply.body);
  }

  Future<IppPrinterInfo> attributes({Duration timeout = const Duration(seconds: 10)}) async {
    final r = await send(getPrinterAttributesRequest(nextId(), uri: uri).encode(), timeout: timeout);
    if (!r.ok) throw IppHttpError(r.statusCode);
    return IppPrinterInfo.from(r);
  }

  /// Common IPP resource paths, tried in order when the path is unknown.
  static const commonPaths = ['/ipp/print', '/ipp', '/ipp/printer', '/printer', '/'];

  /// Finds the IPP path a printer answers on. Returns the client and the
  /// printer's attributes, or null when nothing answers with IPP.
  static Future<(IppClient, IppPrinterInfo)?> probe(
    HttpTransport http, {
    String scheme = 'ipp',
    List<String> paths = commonPaths,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    for (final p in paths) {
      final c = IppClient(http, path: p, uri: '$scheme://${http.authority}$p');
      try {
        return (c, await c.attributes(timeout: timeout));
      } on IppHttpError catch (e) {
        if (e.status == 426) rethrow;
        continue;
      } on FormatException {
        continue;
      }
    }
    return null;
  }
}
