import 'dart:async';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../net/http_transport.dart';
import '../net/ipp_client.dart';
import '../printer/drivers/driver.dart';
import '../printer/drivers/pwg_driver.dart';
import '../printer/ipp.dart';
import '../printer/printer_controller.dart';
import '../printer/usb_printer.dart';
import 'page_composer.dart';
import 'page_encoder.dart';
import 'print_settings.dart';
import 'print_source.dart';

enum JobPhase { preparing, sending, finishing, done, failed, cancelled }

/// Renders, encodes and streams a document to the printer, reporting progress.
class PrintJob extends ChangeNotifier {
  PrintJob({
    required this.source,
    required this.settings,
    required this.printer,
    this.composer = const PageComposer(),
    Future<EncodedPage> Function(EncodeRequest)? encoder,
  }) : _encoder = encoder ?? encodePage;

  final PrintSource source;
  final PrintSettings settings;
  final PrinterController printer;
  final PageComposer composer;
  final Future<EncodedPage> Function(EncodeRequest) _encoder;

  /// A page that is not rendered and compressed within this time fails the
  /// job instead of leaving the progress screen spinning forever.
  static const Duration pageTimeout = Duration(minutes: 2);

  JobPhase phase = JobPhase.preparing;
  String? message;
  int totalSheets = 0;
  int sheetsSent = 0;
  int bytesSent = 0;
  double _pageFraction = 0;
  DateTime? startedAt;
  DateTime? finishedAt;
  bool _cancel = false;

  /// Steps shown in the UI: prepare, compress, send, done.
  int get stepIndex => switch (phase) {
    JobPhase.preparing => sheetsSent == 0 ? 0 : 2,
    JobPhase.sending => 2,
    JobPhase.finishing => 3,
    JobPhase.done => 4,
    _ => -1,
  };

  double get fraction {
    if (phase == JobPhase.done) return 1;
    if (totalSheets == 0) return 0;
    return ((sheetsSent + _pageFraction) / totalSheets).clamp(0.0, 1.0);
  }

  Duration get elapsed => (finishedAt ?? DateTime.now()).difference(startedAt ?? DateTime.now());

  bool get isFinished => phase == JobPhase.done || phase == JobPhase.failed || phase == JobPhase.cancelled;

  void _notify() {
    notifyListeners();
  }

  Future<void> cancel() async {
    if (isFinished) return;
    _cancel = true;
    message = 'Cancelling…';
    _notify();
    await printer.abort();
  }

  Future<EncodedPage> _prepare(int index) async {
    source.prepare(settings);
    final dpi = PageComposer.printDpi(settings);
    final ui.Image img = await composer.render(source, index, settings, dpi);
    final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    final w = img.width;
    final h = img.height;
    img.dispose();
    if (data == null) throw StateError('Could not read page raster');
    final req = EncodeRequest(
      rgba: TransferableTypedData.fromList([data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes)]),
      width: w,
      height: h,
      dpi: dpi,
      driverId: printer.driver.id,
      config: _config,
      pageIndex: index,
    );
    return _encoder(req);
  }

  late final JobConfig _config = JobConfig(
    paper: settings.paper,
    color: settings.color && printer.supportsColor,
    tonerSave: settings.tonerSave,
    density: settings.density,
    halftone: settings.halftone,
    darkness: settings.darkness,
    autoLevels: settings.autoLevels,
    jobName: source.title,
    timestamp: DateTime.now(),
    pjl:
        printer.driver.id == 'zjs' ||
        (printer.deviceId?.commandSets.any((c) => c.toUpperCase().contains('PJL')) ?? false),
    ippFormat: printer.ipp?.bestFormat ?? 'image/pwg-raster',
    ippDpi: printer.ipp?.dpiFor(printer.ipp?.bestFormat ?? 'image/pwg-raster') ?? 300,
    duplex: settings.duplex && printer.supportsDuplex,
  );

  /// Sends a whole document as one IPP Print-Job.
  Future<void> _sendIpp(List<Uint8List> document, JobConfig c, String name) async {
    if (_cancel) throw const _Cancelled();
    final req = printJobRequest(
      printer.nextIppRequestId(),
      jobName: name,
      format: c.ippFormat,
      color: c.color,
      duplex: c.duplex,
      media: PwgIppDriver.pwgMediaName(c.paper),
      uri: printer.ippUri,
    );
    final r = await printer.ippExchange(
      req.encode(),
      document: document,
      onProgress: (sent, total) {
        bytesSent = sent;
        _notify();
      },
    );
    if (!r.ok) {
      final msg = r.group(IppTag.operationAttributes)['status-message']?.firstOrNull;
      throw StateError(
        'The printer refused the job (IPP status 0x${r.statusCode.toRadixString(16)}${msg != null ? ': $msg' : ''})',
      );
    }
  }

  Future<void> _send(Uint8List bytes) async {
    const slice = 128 * 1024;
    var off = 0;
    while (off < bytes.length) {
      if (_cancel) throw const _Cancelled();
      final end = (off + slice).clamp(0, bytes.length);
      await printer.write(Uint8List.sublistView(bytes, off, end));
      bytesSent += end - off;
      off = end;
      _pageFraction = bytes.isEmpty ? 0 : off / bytes.length;
      _notify();
    }
  }

  Future<void> run() async {
    startedAt = DateTime.now();
    source.prepare(settings);
    final pages = settings.selectedPages(source.pageCount);
    final copies = settings.copies.clamp(1, 99);
    totalSheets = pages.length * copies;
    if (pages.isEmpty) {
      phase = JobPhase.failed;
      message = 'No pages selected';
      _notify();
      return;
    }
    phase = JobPhase.preparing;
    message = 'Preparing page 1';
    _notify();

    try {
      await printer.runJob(() async {
        final driver = printer.driver;
        final c = _config;
        final ipp = driver.transport == PrintTransport.ipp;
        final jpegPages = ipp && c.ippFormat == 'image/jpeg';
        final document = <Uint8List>[];
        if (!jpegPages) {
          final head = driver.beginJob(c);
          ipp ? document.add(head) : await _send(head);
        }

        final cache = <int, EncodedPage>{};
        final order = [for (var k = 0; k < copies; k++) ...pages];
        Future<EncodedPage> get(int pageIndex) {
          final hit = cache[pageIndex];
          if (hit != null) return Future.value(hit);
          return _prepare(pageIndex).then((e) {
            if (copies > 1) cache[pageIndex] = e;
            return e;
          });
        }

        Future<EncodedPage>? next = get(order[0]);
        for (var i = 0; i < order.length; i++) {
          if (_cancel) throw const _Cancelled();
          phase = JobPhase.preparing;
          message = 'Preparing page ${i + 1} of ${order.length}';
          _notify();
          final encoded = await next!.timeout(pageTimeout);
          // start preparing the following sheet while this one is sent
          next = i + 1 < order.length ? get(order[i + 1]) : null;
          phase = JobPhase.sending;
          message = 'Sending page ${i + 1} of ${order.length}';
          _pageFraction = 0;
          _notify();
          if (jpegPages) {
            await _sendIpp([encoded.bytes], c, '${c.jobName} (${i + 1})');
          } else if (ipp) {
            document.add(encoded.bytes);
          } else {
            await _send(encoded.bytes);
          }
          sheetsSent = i + 1;
          _pageFraction = 0;
          _notify();
        }
        phase = JobPhase.finishing;
        message = 'Finishing';
        _notify();
        final tail = driver.endJob(c, order.length);
        if (ipp && !jpegPages) {
          if (tail.isNotEmpty) document.add(tail);
          if (c.ippFormat == 'image/urf' && document.isNotEmpty) {
            document[0] = PwgIppDriver.urfFileHeader(order.length);
          }
          message = 'Sending to printer';
          _notify();
          await _sendIpp(document, c, c.jobName);
        } else if (!ipp) {
          await _send(tail);
        }
      });
      phase = JobPhase.done;
      message = totalSheets == 1 ? '1 page sent to the printer' : '$totalSheets pages sent to the printer';
    } on _Cancelled {
      phase = JobPhase.cancelled;
      message = 'Printing was cancelled';
    } on UsbWriteException catch (e) {
      if (_cancel || e.code == 'CANCELLED') {
        phase = JobPhase.cancelled;
        message = 'Printing was cancelled';
      } else {
        phase = JobPhase.failed;
        message = switch (e.code) {
          'TIMEOUT' =>
            'The printer stopped accepting data. Check that it has paper, '
                'the door is closed and no light is blinking.',
          'DISCONNECTED' => 'The printer was disconnected.',
          _ => 'USB error: ${e.message}',
        };
        await printer.abort();
      }
    } on NetworkUnreachable catch (e) {
      if (_cancel) {
        phase = JobPhase.cancelled;
        message = 'Printing was cancelled';
      } else {
        phase = JobPhase.failed;
        message = '${e.message}. Check that the printer is on and connected to the same Wi‑Fi.';
      }
    } on IppHttpError catch (e) {
      phase = JobPhase.failed;
      message = e.toString();
    } on TimeoutException {
      phase = JobPhase.failed;
      message = 'Preparing the page took too long. Close the app completely, open it again and retry.';
      await printer.abort();
    } catch (e) {
      phase = JobPhase.failed;
      message = e is StateError ? e.message : e.toString();
    } finally {
      finishedAt = DateTime.now();
      _notify();
    }
  }
}

class _Cancelled implements Exception {
  const _Cancelled();
}
