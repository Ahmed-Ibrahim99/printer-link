import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../printer/usb_printer.dart';

/// One HTTP response.
class HttpReply {
  HttpReply(this.status, this.headers, this.body);

  final int status;

  /// Lower-case header names.
  final Map<String, String> headers;
  final Uint8List body;

  String get text => utf8.decode(body, allowMalformed: true);

  String? header(String name) => headers[name.toLowerCase()];

  @override
  String toString() => 'HTTP $status (${body.length} bytes)';
}

/// Thrown when a printer or scanner cannot be reached at all.
class NetworkUnreachable implements Exception {
  NetworkUnreachable(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Sends HTTP requests to a printer, either over the network or over an
/// IPP-over-USB interface. Used for IPP printing and eSCL scanning.
abstract class HttpTransport {
  /// Value for the Host header and ipp:// URIs ("localhost" over USB).
  String get authority;

  Future<HttpReply> request(
    String method,
    String path, {
    Map<String, String> headers = const {},
    List<Uint8List> body = const [],
    void Function(int sent, int total)? onProgress,
    Duration timeout = const Duration(seconds: 60),
  });

  /// Aborts requests in flight.
  void abort();
  void close();
}

/// Converts an absolute URL (as found in Location headers) to a path.
String pathOf(String urlOrPath) {
  if (urlOrPath.startsWith('/')) return urlOrPath;
  final u = Uri.tryParse(urlOrPath);
  if (u == null || !u.hasScheme) return '/$urlOrPath';
  return u.hasQuery ? '${u.path}?${u.query}' : u.path;
}

/// HTTP over TCP/IP (Wi-Fi printers).
class NetHttpTransport implements HttpTransport {
  NetHttpTransport(this.host, this.port, {this.tls = false})
    : _client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 6)
        ..idleTimeout = const Duration(seconds: 10)
        // Printers use self-signed certificates.
        ..badCertificateCallback = ((cert, host, port) => true)
        ..userAgent = 'PrintLink';

  final String host;
  final int port;
  final bool tls;
  HttpClient _client;

  bool get _ipv6 => host.contains(':');

  @override
  String get authority => '${_ipv6 ? '[$host]' : host}:$port';

  Uri _uri(String path) {
    final p = pathOf(path);
    final q = p.indexOf('?');
    return Uri(
      scheme: tls ? 'https' : 'http',
      host: host,
      port: port,
      path: q < 0 ? p : p.substring(0, q),
      query: q < 0 ? null : p.substring(q + 1),
    );
  }

  @override
  Future<HttpReply> request(
    String method,
    String path, {
    Map<String, String> headers = const {},
    List<Uint8List> body = const [],
    void Function(int sent, int total)? onProgress,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final total = body.fold<int>(0, (a, b) => a + b.length);
    try {
      final req = await _client.openUrl(method, _uri(path)).timeout(const Duration(seconds: 8));
      headers.forEach(req.headers.set);
      if (method != 'GET' && method != 'DELETE' || total > 0) req.contentLength = total;
      var sent = 0;
      for (final part in body) {
        const slice = 64 * 1024;
        for (var off = 0; off < part.length; off += slice) {
          final end = off + slice < part.length ? off + slice : part.length;
          req.add(Uint8List.sublistView(part, off, end));
          await req.flush().timeout(timeout);
          sent += end - off;
          onProgress?.call(sent, total);
        }
      }
      final resp = await req.close().timeout(timeout);
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in resp.timeout(timeout)) {
        bytes.add(chunk);
      }
      final h = <String, String>{};
      resp.headers.forEach((name, values) => h[name.toLowerCase()] = values.join(', '));
      return HttpReply(resp.statusCode, h, bytes.takeBytes());
    } on SocketException catch (e) {
      throw NetworkUnreachable(_socketMessage(e));
    } on HandshakeException catch (e) {
      throw NetworkUnreachable('Secure connection failed (${e.message})');
    } on TimeoutException {
      throw NetworkUnreachable('The printer did not answer in time');
    } on HttpException catch (e) {
      throw NetworkUnreachable('Connection dropped (${e.message})');
    }
  }

  static String _socketMessage(SocketException e) {
    final code = e.osError?.errorCode;
    // ECONNREFUSED 111, EHOSTUNREACH 113, ENETUNREACH 101, ETIMEDOUT 110
    if (code == 111) return 'The printer refused the connection';
    if (code == 113 || code == 101) return 'The printer is not reachable on this network';
    if (code == 110) return 'The printer did not answer in time';
    return 'Network error: ${e.osError?.message ?? e.message}';
  }

  @override
  void abort() {
    _client.close(force: true);
    _client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 6)
      ..badCertificateCallback = ((cert, host, port) => true)
      ..userAgent = 'PrintLink';
  }

  @override
  void close() => _client.close(force: true);
}

/// HTTP over the IPP-over-USB interface (USB printer class, protocol 4).
/// One request at a time; the response is read by the platform side.
class UsbHttpTransport implements HttpTransport {
  UsbHttpTransport(this.api);

  final UsbPrinterApi api;
  Future<void> _queue = Future.value();

  @override
  String get authority => 'localhost';

  @override
  Future<HttpReply> request(
    String method,
    String path, {
    Map<String, String> headers = const {},
    List<Uint8List> body = const [],
    void Function(int sent, int total)? onProgress,
    Duration timeout = const Duration(seconds: 60),
  }) {
    final done = Completer<HttpReply>();
    _queue = _queue.then((_) async {
      try {
        done.complete(await _send(method, path, headers, body, onProgress, timeout));
      } catch (e, st) {
        done.completeError(e, st);
      }
    });
    return done.future;
  }

  Future<HttpReply> _send(
    String method,
    String path,
    Map<String, String> headers,
    List<Uint8List> body,
    void Function(int, int)? onProgress,
    Duration timeout,
  ) async {
    final total = body.fold<int>(0, (a, b) => a + b.length);
    final head = StringBuffer('$method ${pathOf(path)} HTTP/1.1\r\nHost: localhost\r\n');
    headers.forEach((k, v) => head.write('$k: $v\r\n'));
    if (total > 0 || method == 'POST' || method == 'PUT') head.write('Content-Length: $total\r\n');
    head.write('Connection: keep-alive\r\n\r\n');
    final headBytes = ascii.encode(head.toString());
    final first = body.isNotEmpty && body.first.length < 64 * 1024 ? body.first : null;
    await api.write(Uint8List.fromList([...headBytes, ...?first]));
    var sent = first?.length ?? 0;
    for (final part in body.skip(first == null ? 0 : 1)) {
      const slice = 128 * 1024;
      for (var off = 0; off < part.length; off += slice) {
        final end = off + slice < part.length ? off + slice : part.length;
        await api.write(Uint8List.sublistView(part, off, end));
        sent += end - off;
        onProgress?.call(sent, total);
      }
    }
    final (status, resp, rawHead) = await api.readHttpResponse(timeoutMs: timeout.inMilliseconds);
    final h = <String, String>{};
    for (final line in rawHead.split('\r\n').skip(1)) {
      final i = line.indexOf(':');
      if (i > 0) h[line.substring(0, i).trim().toLowerCase()] = line.substring(i + 1).trim();
    }
    return HttpReply(status, h, resp);
  }

  @override
  void abort() {
    api.cancelWrite();
  }

  @override
  void close() {}
}
