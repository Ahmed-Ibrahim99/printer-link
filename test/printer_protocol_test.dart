import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:printlink/printer/jbig_encoder.dart';
import 'package:printlink/printer/mono_bitmap.dart';
import 'package:printlink/printer/test_pattern.dart';
import 'package:printlink/printer/zjs_writer.dart';

import 'support/jbig_decoder.dart';

void expectSameImage(MonoBitmap a, MonoBitmap b) {
  expect(a.width, b.width);
  expect(a.height, b.height);
  for (var y = 0; y < a.height; y++) {
    for (var i = 0; i < a.bytesPerRow; i++) {
      final av = a.data[y * a.bytesPerRow + i];
      final bv = b.data[y * b.bytesPerRow + i];
      if (av != bv) {
        fail('pixel mismatch at row $y byte $i: ${av.toRadixString(2)} vs ${bv.toRadixString(2)}');
      }
    }
  }
}

/// Parses a ZjStream job into (type, items, payload) records.
class Chunk {
  Chunk(this.type, this.items, this.reserved, this.payload);
  final int type;
  final int items;
  final int reserved;
  final Uint8List payload;

  Map<int, int> get itemMap {
    final m = <int, int>{};
    final bd = ByteData.sublistView(payload);
    for (var i = 0; i < items; i++) {
      expect(bd.getUint32(i * 12), 12);
      expect(bd.getUint8(i * 12 + 6), 1, reason: 'item type must be UINT32');
      m[bd.getUint16(i * 12 + 4)] = bd.getUint32(i * 12 + 8);
    }
    return m;
  }
}

({String pjlHead, List<Chunk> chunks, String pjlTail}) parseJob(Uint8List job) {
  final magic = _indexOf(job, ascii.encode('JZJZ'));
  expect(magic, greaterThan(0));
  final head = latin1.decode(job.sublist(0, magic));
  var p = magic + 4;
  final chunks = <Chunk>[];
  while (true) {
    final bd = ByteData.sublistView(job, p, p + 16);
    final size = bd.getUint32(0);
    final type = bd.getUint32(4);
    expect(bd.getUint8(14), 0x5a);
    expect(bd.getUint8(15), 0x5a);
    chunks.add(Chunk(type, bd.getUint32(8), bd.getUint16(12), Uint8List.sublistView(job, p + 16, p + size)));
    p += size;
    if (type == ZjType.endDoc) break;
  }
  return (pjlHead: head, chunks: chunks, pjlTail: latin1.decode(job.sublist(p)));
}

int _indexOf(Uint8List hay, List<int> needle) {
  outer:
  for (var i = 0; i + needle.length <= hay.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (hay[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}

Uint8List bieFromPage(List<Chunk> pageChunks) {
  final b = BytesBuilder();
  for (final c in pageChunks) {
    if (c.type == ZjType.jbigBih || c.type == ZjType.jbigBid) b.add(c.payload);
  }
  return b.toBytes();
}

void main() {
  group('JBIG encoder', () {
    test('BIH matches the foo2zjs -z2 parameters', () {
      final h = JbigEncoder.header(4992, 7016);
      expect(h, [0, 0, 1, 0, 0, 0, 0x13, 0x80, 0, 0, 0x1b, 0x68, 0, 0, 0, 128, 0, 0, 3, 0x5c]);
    });

    test('blank page compresses to a tiny stream and decodes back', () {
      final page = MonoBitmap(4992, 7016);
      final bie = JbigEncoder.encode(page.data, page.width, page.height);
      expect(bie.length, lessThan(20 + 55 * 8)); // ~55 stripes, a few bytes each
      expectSameImage(decodeBie(bie), page);
    });

    test('all black page round-trips', () {
      final page = MonoBitmap(640, 300)..data.fillRange(0, 80 * 300, 0xff);
      expectSameImage(decodeBie(JbigEncoder.encode(page.data, 640, 300)), page);
    });

    test('width not multiple of 8: padding bits are ignored', () {
      final page = syntheticPage(1001, 450, seed: 9);
      // dirty the padding bits: the encoder must clear them
      final dirty = Uint8List.fromList(page.data);
      for (var y = 0; y < page.height; y++) {
        dirty[y * page.bytesPerRow + page.bytesPerRow - 1] |= 0x7f;
      }
      final bie = JbigEncoder.encode(dirty, 1001, 450);
      expectSameImage(decodeBie(bie), page);
      // caller's buffer untouched
      expect(dirty[page.bytesPerRow - 1] & 0x7f, 0x7f);
    });

    for (final seed in [1, 2, 3, 7]) {
      test('synthetic page round-trips (seed $seed)', () {
        final page = syntheticPage(1280, 1100, seed: seed);
        final bie = JbigEncoder.encode(page.data, page.width, page.height);
        expectSameImage(decodeBie(bie), page);
      });
    }

    test('full A4 600 dpi page round-trips', () {
      final page = padRight(syntheticPage(4960, 7016, seed: 11), 4992);
      final bie = JbigEncoder.encode(page.data, page.width, page.height);
      expectSameImage(decodeBie(bie), page);
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('stuffing: no unstuffed 0xFF inside stripe data', () {
      final page = syntheticPage(2048, 512, seed: 5);
      final bie = JbigEncoder.encode(page.data, page.width, page.height);
      var markers = 0;
      for (var i = 20; i < bie.length - 1; i++) {
        if (bie[i] == 0xff) {
          expect(bie[i + 1] == 0x00 || bie[i + 1] == 0x02, isTrue, reason: 'at $i');
          if (bie[i + 1] == 0x02) markers++;
          i++;
        }
      }
      expect(markers, 512 ~/ 128);
    });
  });

  group('ZjStream writer (HP LaserJet Pro P1102, foo2zjs -z2 -P)', () {
    final stamp = DateTime(2026, 12, 6, 9, 5, 7);

    test('PJL header and trailer are exactly as foo2zjs writes them', () {
      final w = ZjsWriter(const ZjsJobOptions(density: 3), timestamp: stamp)..beginDocument();
      w.addPage(MonoBitmap(4992, 7016), realWidth: 4960);
      final job = parseJob(w.endDocument());
      expect(
        job.pjlHead,
        '\x1b%-12345X@PJL JOB\n'
        '@PJL SET JAMRECOVERY=OFF\n'
        '@PJL SET DENSITY=3\n'
        '@PJL SET ECONOMODE=OFF\n'
        '@PJL SET RET=MEDIUM\n'
        '@PJL INFO STATUS\n'
        '@PJL USTATUS DEVICE = ON\n'
        '@PJL USTATUS JOB = ON\n'
        '@PJL USTATUS PAGE = ON\n'
        '@PJL USTATUS TIMED = 30\n'
        '@PJL SET JOBATTR="JobAttr4=20261206090507"\x00'
        '\x1b%-12345X',
      );
      expect(job.pjlTail, '\x1b%-12345X@PJL EOJ\n\x1b%-12345X');
    });

    test('chunk sequence and items for a simplex A4 page', () {
      final page = padRight(syntheticPage(4960, 7016, seed: 3), 4992);
      final w = ZjsWriter(const ZjsJobOptions(paper: PaperSize.a4), timestamp: stamp)
        ..beginDocument()
        ..addPage(page, realWidth: 4960);
      final job = parseJob(w.endDocument());
      final types = job.chunks.map((c) => c.type).toList();
      expect(types.first, ZjType.startDoc);
      expect(types[1], ZjType.startPage);
      expect(types[2], ZjType.jbigBih);
      expect(types.sublist(types.length - 3), [ZjType.endJbig, ZjType.endPage, ZjType.endDoc]);
      expect(types.sublist(3, types.length - 3).every((t) => t == ZjType.jbigBid), isTrue);

      final doc = job.chunks[0];
      expect(doc.items, 2);
      expect(doc.reserved, 24);
      expect(doc.itemMap, {ZjItem.dmCollate: 0, ZjItem.dmDuplex: 1});

      final sp = job.chunks[1];
      expect(sp.items, 13);
      expect(sp.reserved, 156);
      // order matters for the printer firmware
      final ids = [for (var i = 0; i < 13; i++) ByteData.sublistView(sp.payload).getUint16(i * 12 + 4)];
      expect(ids, [17, 18, 16, 12, 13, 7, 8, 9, 22, 5, 4, 3, 6]);
      expect(sp.itemMap, {
        ZjItem.videoX: 4960,
        ZjItem.videoY: 7016,
        ZjItem.videoBpp: 1,
        ZjItem.rasterX: 4960,
        ZjItem.rasterY: 7016,
        ZjItem.nbie: 1,
        ZjItem.resolutionX: 600,
        ZjItem.resolutionY: 600,
        ZjItem.ret: 1,
        ZjItem.dmDefaultSource: 7,
        ZjItem.dmCopies: 1,
        ZjItem.dmPaper: 9,
        ZjItem.dmMediaType: 1,
      });

      // BIH chunk is exactly 20 bytes, BID chunks 64 KiB except the last
      expect(job.chunks[2].payload.length, 20);
      final bids = job.chunks.where((c) => c.type == ZjType.jbigBid).toList();
      for (final b in bids.take(bids.length - 1)) {
        expect(b.payload.length, 65536);
      }
      final bie = JbigEncoder.encode(page.data, page.width, page.height);
      final lastLen = (bie.length - 20) % 65536 == 0 ? 65536 : (bie.length - 20) % 65536;
      expect(bids.last.payload.length, 16 + ((lastLen + 3) ~/ 4) * 4);

      // decoding what was sent gives back the page
      final sent = bieFromPage(job.chunks);
      final trimmed = Uint8List.sublistView(sent, 0, bie.length);
      expect(trimmed, bie);
      expect(sent.sublist(bie.length).every((b) => b == 0), isTrue);
      expectSameImage(decodeBie(bie), page);
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('toner saver adds ECONOMODE item first and PJL ECONOMODE=ON', () {
      final w = ZjsWriter(const ZjsJobOptions(paper: PaperSize.letter, tonerSave: true, density: 5), timestamp: stamp)
        ..beginDocument()
        ..addPage(MonoBitmap(5120, 6600), realWidth: 5100);
      final job = parseJob(w.endDocument());
      expect(job.pjlHead, contains('@PJL SET ECONOMODE=ON\n'));
      expect(job.pjlHead, contains('@PJL SET DENSITY=5\n'));
      final sp = job.chunks[1];
      expect(sp.items, 14);
      expect(sp.reserved, 168);
      expect(ByteData.sublistView(sp.payload).getUint16(4), ZjItem.economode);
      expect(sp.itemMap[ZjItem.economode], 1);
      expect(sp.itemMap[ZjItem.dmPaper], 1);
      expect(sp.itemMap[ZjItem.rasterX], 5100);
    });

    test('incremental output equals one-shot output', () {
      final page = padRight(syntheticPage(4960, 1200, seed: 2), 4992);
      final a = ZjsWriter(const ZjsJobOptions(), timestamp: stamp)
        ..beginDocument()
        ..addPage(page, realWidth: 4960)
        ..addPage(page, realWidth: 4960);
      final whole = a.endDocument();

      final b = ZjsWriter(const ZjsJobOptions(), timestamp: stamp);
      final parts = BytesBuilder();
      b.beginDocument();
      parts.add(b.takeBytes());
      b.addPage(page, realWidth: 4960);
      parts.add(b.takeBytes());
      b.addPage(page, realWidth: 4960);
      parts.add(b.takeBytes());
      parts.add(b.endDocument());
      expect(parts.toBytes(), whole);
      expect(parseJob(whole).chunks.where((c) => c.type == ZjType.startPage).length, 2);
    });

    test('rejects widths that are not padded to 128 dots', () {
      final w = ZjsWriter(const ZjsJobOptions())..beginDocument();
      expect(() => w.addPage(MonoBitmap(4960, 100), realWidth: 4960), throwsArgumentError);
    });
  });

  group('halftoning', () {
    test('white stays white, black becomes solid, padding stays white', () {
      final white = Uint8List(100 * 140)..fillRange(0, 100 * 140, 255);
      final w = halftonePage(gray: white, srcWidth: 100, srcHeight: 140, pageWidth: 4960, pageHeight: 7016);
      expect(w.width, 4992);
      expect(w.countBlack(), 0);

      final black = Uint8List(100 * 140);
      for (final mode in HalftoneMode.values) {
        final b = halftonePage(
          gray: black,
          srcWidth: 100,
          srcHeight: 140,
          pageWidth: 4960,
          pageHeight: 700,
          mode: mode,
        );
        expect(b.countBlack(), 4960 * 700, reason: mode.name);
        expect(b.get(4961, 10), isFalse);
      }
    });

    test('mid grey gives roughly half coverage in both modes', () {
      final gray = Uint8List(200 * 200)..fillRange(0, 200 * 200, 128);
      for (final mode in HalftoneMode.values) {
        final b = halftonePage(
          gray: gray,
          srcWidth: 200,
          srcHeight: 200,
          pageWidth: 1200,
          pageHeight: 1200,
          mode: mode,
        );
        final ratio = b.countBlack() / (1200 * 1200);
        // photo mode lightens mid tones for dot gain
        expect(
          ratio,
          inInclusiveRange(mode == HalftoneMode.photo ? 0.25 : 0.4, mode == HalftoneMode.photo ? 0.45 : 0.6),
          reason: mode.name,
        );
      }
    });

    test('darkness adjusts coverage monotonically', () {
      final gray = Uint8List(64 * 64)..fillRange(0, 64 * 64, 160);
      double cov(double d) {
        final b = halftonePage(gray: gray, srcWidth: 64, srcHeight: 64, pageWidth: 512, pageHeight: 512, darkness: d);
        return b.countBlack() / (512 * 512);
      }

      expect(cov(-0.8), lessThan(cov(0)));
      expect(cov(0), lessThan(cov(0.8)));
    });
  });
}
