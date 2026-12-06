import 'dart:convert';
import 'dart:typed_data';

import 'jbig_encoder.dart';
import 'mono_bitmap.dart';

/// ZjStream chunk types (zjs.h).
abstract final class ZjType {
  static const startDoc = 0;
  static const endDoc = 1;
  static const startPage = 2;
  static const endPage = 3;
  static const jbigBih = 4;
  static const jbigBid = 5;
  static const endJbig = 6;
}

/// ZjStream item ids (zjs.h).
abstract final class ZjItem {
  static const dmCollate = 1;
  static const dmDuplex = 2;
  static const dmPaper = 3;
  static const dmCopies = 4;
  static const dmDefaultSource = 5;
  static const dmMediaType = 6;
  static const nbie = 7;
  static const resolutionX = 8;
  static const resolutionY = 9;
  static const rasterX = 12;
  static const rasterY = 13;
  static const videoBpp = 16;
  static const videoX = 17;
  static const videoY = 18;
  static const ret = 22;
  static const economode = 23;
}

/// Media/paper codes understood by the P1102 (Windows DMPAPER_* values).
enum PaperSize {
  // Dot sizes at 600 dpi are the ones foo2zjs-wrapper passes to Ghostscript.
  a4('A4', 9, 210.0, 297.0, 4960, 7016),
  letter('Letter', 1, 215.9, 279.4, 5100, 6600),
  legal('Legal', 5, 215.9, 355.6, 5100, 8400),
  a5('A5', 11, 148.0, 210.0, 3496, 4960),
  executive('Executive', 7, 184.15, 266.7, 4350, 6300);

  const PaperSize(this.label, this.dmPaper, this.widthMm, this.heightMm,
      this.widthDots600, this.heightDots600);

  final String label;
  final int dmPaper;
  final double widthMm;
  final double heightMm;
  final int widthDots600;
  final int heightDots600;

  double get aspect => widthMm / heightMm;

  static PaperSize byName(String? name) =>
      PaperSize.values.firstWhere((p) => p.name == name, orElse: () => PaperSize.a4);
}

class ZjsJobOptions {
  const ZjsJobOptions({
    this.paper = PaperSize.a4,
    this.tonerSave = false,
    this.density = 3,
    this.mediaType = 1, // DMMEDIA_STANDARD
    this.source = 7, // DMBIN_AUTO
    this.resolution = 600,
  });

  final PaperSize paper;
  final bool tonerSave;

  /// PJL print density, 1 (light) .. 5 (dark). The printer default is 3.
  final int density;
  final int mediaType;
  final int source;
  final int resolution;
}

/// Builds a ZjStream print job for the HP LaserJet Pro P1102 / P1102w /
/// P1566 / P1606dn family ("foo2zjs -z2 -P" protocol, 600x600 dpi, 1 bpp).
///
/// All integers are big-endian. Usage:
///   final w = ZjsWriter(options);
///   w.beginDocument();
///   w.addPage(bitmap);   // repeat
///   final bytes = w.endDocument();
class ZjsWriter {
  ZjsWriter(this.options, {DateTime? timestamp})
      : _timestamp = timestamp ?? DateTime.now();

  final ZjsJobOptions options;
  final DateTime _timestamp;
  final BytesBuilder _out = BytesBuilder(copy: false);
  int _pages = 0;

  /// Size of BID chunks; the printer misbehaves with other chunk sizes.
  static const int bidChunkSize = 65536;

  /// Extra zero padding after the final BID chunk (foo2zjs default).
  static const int extraPad = 16;

  static const _uel = '\x1b%-12345X';

  int get pageCount => _pages;

  /// Returns the bytes produced so far and clears the internal buffer, so a
  /// job can be streamed to the printer page by page.
  Uint8List takeBytes() => _out.takeBytes();

  static String _two(int v) => v.toString().padLeft(2, '0');

  String _jobAttrTime() {
    final t = _timestamp;
    return '${t.year.toString().padLeft(4, '0')}${_two(t.month)}${_two(t.day)}'
        '${_two(t.hour)}${_two(t.minute)}${_two(t.second)}';
  }

  /// PJL preamble + "JZJZ" magic + START_DOC chunk.
  void beginDocument() {
    final density = options.density.clamp(1, 5);
    final pjl = StringBuffer()
      ..write('$_uel@PJL JOB\n')
      ..write('@PJL SET JAMRECOVERY=OFF\n')
      ..write('@PJL SET DENSITY=$density\n')
      ..write('@PJL SET ECONOMODE=${options.tonerSave ? 'ON' : 'OFF'}\n')
      ..write('@PJL SET RET=MEDIUM\n')
      ..write('@PJL INFO STATUS\n')
      ..write('@PJL USTATUS DEVICE = ON\n')
      ..write('@PJL USTATUS JOB = ON\n')
      ..write('@PJL USTATUS PAGE = ON\n')
      ..write('@PJL USTATUS TIMED = 30\n')
      ..write('@PJL SET JOBATTR="JobAttr4=${_jobAttrTime()}"');
    _out.add(ascii.encode(pjl.toString()));
    _out.addByte(0); // NUL terminator after JOBATTR
    _out.add(ascii.encode(_uel));
    _out.add(ascii.encode('JZJZ'));

    // simplex: DMCOLLATE=0, DMDUPLEX=1 (off)
    _chunk(ZjType.startDoc, [
      (ZjItem.dmCollate, 0),
      (ZjItem.dmDuplex, 1),
    ]);
  }

  /// Adds one page. The bitmap must be [MonoBitmap] whose [MonoBitmap.width]
  /// is already padded to a multiple of 128 dots; [realWidth] is the logical
  /// page width in dots (e.g. 4960 for A4).
  void addPage(MonoBitmap page, {required int realWidth}) {
    if (page.width % 128 != 0) {
      throw ArgumentError('Page width must be a multiple of 128 dots');
    }
    addEncodedPage(JbigEncoder.encode(page.data, page.width, page.height),
        realWidth: realWidth);
  }

  /// Adds a page from an already JBIG encoded BIE (20 byte BIH + data).
  void addEncodedPage(Uint8List bie, {required int realWidth}) {
    final bih = ByteData.sublistView(bie, 0, 20);
    final w = bih.getUint32(4);
    final h = bih.getUint32(8);
    if (w % 128 != 0 || realWidth > w) {
      throw ArgumentError('Bad page geometry: width $w, real width $realWidth');
    }
    _pages++;

    final items = <(int, int)>[
      if (options.tonerSave) (ZjItem.economode, 1),
      (ZjItem.videoX, realWidth), // RealWidth / Bpp, Bpp = 1
      (ZjItem.videoY, h),
      (ZjItem.videoBpp, 1),
      (ZjItem.rasterX, realWidth),
      (ZjItem.rasterY, h),
      (ZjItem.nbie, 1),
      (ZjItem.resolutionX, options.resolution),
      (ZjItem.resolutionY, options.resolution),
      (ZjItem.ret, 1),
      (ZjItem.dmDefaultSource, options.source),
      (ZjItem.dmCopies, 1),
      (ZjItem.dmPaper, options.paper.dmPaper),
      (ZjItem.dmMediaType, options.mediaType),
    ];
    _chunk(ZjType.startPage, items);

    // BIH: 20 bytes, its own chunk.
    _header(ZjType.jbigBih, 20, 0, 0);
    _out.add(Uint8List.sublistView(bie, 0, 20));

    // BID: 64 KiB chunks, the last one padded to 4 bytes + extraPad.
    var off = 20;
    while (off < bie.length) {
      final len = (bie.length - off) > bidChunkSize ? bidChunkSize : bie.length - off;
      final last = off + len >= bie.length;
      final padLen = last ? extraPad + 4 * ((len + 3) ~/ 4) - len : 0;
      _header(ZjType.jbigBid, len + padLen, 0, 0);
      _out.add(Uint8List.sublistView(bie, off, off + len));
      if (padLen > 0) _out.add(Uint8List(padLen));
      off += len;
    }

    _header(ZjType.endJbig, 0, 0, 0);
    _header(ZjType.endPage, 0, 0, 0);
  }

  /// END_DOC chunk + PJL end of job. Returns all bytes not yet taken with
  /// [takeBytes] (the whole job when [takeBytes] was never called).
  Uint8List endDocument() {
    _header(ZjType.endDoc, 0, 0, 0);
    _out.add(ascii.encode('$_uel@PJL EOJ\n$_uel'));
    return _out.takeBytes();
  }

  void _chunk(int type, List<(int, int)> items) {
    final itemBytes = items.length * 12;
    _header(type, itemBytes, items.length, itemBytes);
    for (final (id, value) in items) {
      final b = ByteData(12)
        ..setUint32(0, 12)
        ..setUint16(4, id)
        ..setUint8(6, 1) // ZJIT_UINT32
        ..setUint8(7, 0)
        ..setUint32(8, value);
      _out.add(b.buffer.asUint8List());
    }
  }

  /// 16 byte chunk header: size, type, items, reserved, 'ZZ' signature.
  void _header(int type, int payload, int items, int reserved) {
    final b = ByteData(16)
      ..setUint32(0, 16 + payload)
      ..setUint32(4, type)
      ..setUint32(8, items)
      ..setUint16(12, reserved)
      ..setUint8(14, 0x5a)
      ..setUint8(15, 0x5a);
    _out.add(b.buffer.asUint8List());
  }
}
