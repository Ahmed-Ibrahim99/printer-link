import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:printlink/printer/device_id.dart';
import 'package:printlink/printer/drivers/canon_bj_driver.dart';
import 'package:printlink/printer/drivers/driver.dart';
import 'package:printlink/printer/drivers/pcl_driver.dart';
import 'package:printlink/printer/drivers/ps_driver.dart';
import 'package:printlink/printer/drivers/pwg_driver.dart';
import 'package:printlink/printer/drivers/raster_util.dart';
import 'package:printlink/printer/ipp.dart';
import 'package:printlink/printer/zjs_writer.dart';

/// A synthetic 300 dpi page: white paper with a black box in the top-left
/// quarter, a red box top-right and a 50% grey band across the middle.
PageRaster testPage(PaperSize paper) {
  final w = (paper.widthMm / 25.4 * 300).round();
  final h = (paper.heightMm / 25.4 * 300).round();
  final rgba = Uint8List(w * h * 4)..fillRange(0, w * h * 4, 255);
  void box(int x0, int y0, int x1, int y1, int r, int g, int b) {
    for (var y = y0; y < y1; y++) {
      for (var x = x0; x < x1; x++) {
        final o = (y * w + x) * 4;
        rgba[o] = r;
        rgba[o + 1] = g;
        rgba[o + 2] = b;
      }
    }
  }

  box(300, 300, w ~/ 2, h ~/ 4, 0, 0, 0); // black
  box(w ~/ 2 + 50, 300, w - 300, h ~/ 4, 255, 0, 0); // red
  box(300, h ~/ 2, w - 300, h ~/ 2 + 300, 128, 128, 128); // grey band
  return PageRaster(rgba: rgba, width: w, height: h, dpi: 300);
}

int indexOf(Uint8List hay, List<int> needle, [int from = 0]) {
  outer:
  for (var i = from; i + needle.length <= hay.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (hay[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}

void main() {
  group('PackBits', () {
    test('round trips random and repetitive data', () {
      final data = Uint8List.fromList([
        ...List.filled(300, 0),
        1, 2, 3, 4, 5,
        ...List.filled(3, 9),
        for (var i = 0; i < 400; i++) (i * 37) & 0xff,
        7,
      ]);
      final p = packBits(data);
      expect(p.length, lessThan(data.length));
      expect(unpackBits(p, data.length), data);
      // 128 must never be emitted as a header (Canon uses it as line end)
      var i = 0;
      while (i < p.length) {
        final n = p[i++];
        expect(n, isNot(128));
        i += n < 128 ? n + 1 : 1;
      }
    });
  });

  group('driver detection', () {
    DeviceFacts f(String id, {int vid = 0, bool ipp = false}) =>
        DeviceFacts(deviceId: DeviceId.parse(id), vendorId: vid, hasIppUsb: ipp);

    test('HP P1102 -> ZjStream', () {
      expect(detectDriver(f('MFG:Hewlett-Packard;MDL:HP LaserJet Professional P1102;CMD:ZJS,PJL;', vid: 0x03f0)), 'zjs');
    });
    test('Canon PIXMA MP140 -> Canon BJ', () {
      expect(detectDriver(f('MFG:Canon;CMD:BJL,BJRaster3,BSCCe;SOJ:TXT01;MDL:MP140 series;CLS:PRINTER;', vid: 0x04a9)),
          'canon_bj');
      expect(detectDriver(f('MFG:Canon;MDL:MP140 series;CLS:PRINTER;', vid: 0x04a9)), 'canon_bj');
    });
    test('PCL and PostScript lasers', () {
      expect(detectDriver(f('MFG:Hewlett-Packard;MDL:HP LaserJet 1320 series;CMD:PJL,MLC,PCL,PCLXL,POSTSCRIPT;')),
          'pcl');
      expect(detectDriver(f('MFG:Brother;CMD:PJL,PCL,PCLXL;MDL:HL-L2350DW series;')), 'pcl');
      expect(detectDriver(f('MFG:Xerox;CMD:POSTSCRIPT;MDL:Phaser;')), 'ps');
    });
    test('IPP over USB for unknown languages, null when nothing known', () {
      expect(detectDriver(f('MFG:Epson;CMD:ESCPL2,BDC;MDL:ET-2810;', ipp: true)), 'ipp');
      expect(detectDriver(f('MFG:Epson;CMD:ESCPL2,BDC;MDL:L120;')), isNull);
    });
  });

  group('PCL 5 driver', () {
    test('job framing and raster decodes to the page', () {
      const d = PclDriver();
      const c = JobConfig(paper: PaperSize.a4, pjl: true, jobName: 'Test');
      final head = d.beginJob(c);
      expect(latin1.decode(head), startsWith('\x1b%-12345X@PJL JOB NAME="Test"'));
      expect(latin1.decode(head), endsWith('@PJL ENTER LANGUAGE=PCL\r\n\x1bE'));
      final page = d.encodePage(testPage(PaperSize.a4), c, 0);
      final s = latin1.decode(page);
      expect(s, startsWith('\x1b&l26A'));
      expect(s, contains('\x1b*t600R'));
      expect(s, contains('\x1b*b2M'));
      expect(s, endsWith('\x1b*rB\x0c'));
      expect(latin1.decode(d.endJob(c, 1)), '\x1bE\x1b%-12345X@PJL EOJ\r\n\x1b%-12345X');

      // decode rows: ESC*b#W (data) / ESC*b#Y (skip)
      final rasterW = PaperSize.a4.widthDots600 - 2 * PclDriver.logicalLeft;
      final bpl = (rasterW + 7) >> 3;
      final rows = <Uint8List>[];
      var p = indexOf(page, '\x1b*b2M'.codeUnits) + 5;
      while (true) {
        final esc = indexOf(page, [0x1b, 0x2a, 0x62], p); // ESC*b
        final end = indexOf(page, '\x1b*rB'.codeUnits, p);
        if (esc < 0 || esc > end) break;
        var q = esc + 3;
        var n = 0;
        while (page[q] >= 0x30 && page[q] <= 0x39) {
          n = n * 10 + page[q] - 0x30;
          q++;
        }
        final cmd = page[q];
        q++;
        if (cmd == 0x59) {
          for (var k = 0; k < n; k++) {
            rows.add(Uint8List(bpl));
          }
          p = q;
        } else {
          expect(cmd, 0x57);
          rows.add(unpackBits(Uint8List.sublistView(page, q, q + n), bpl));
          p = q + n;
        }
      }
      // black box: 300..w/2 px at 300dpi -> 600dpi 600..; minus 150 logical offset
      bool black(int x, int y) => y < rows.length && (rows[y][x >> 3] & (0x80 >> (x & 7))) != 0;
      expect(black(1000 - 150, 900), isTrue); // inside black box
      expect(black(4000 - 150, 300), isFalse); // paper
      // grey band roughly half covered
      final yBand = (PaperSize.a4.heightDots600 / 2 + 200).round();
      var on = 0;
      for (var x = 1000; x < 3000; x++) {
        if (black(x, yBand)) on++;
      }
      expect(on / 2000, inInclusiveRange(0.3, 0.7));
    });
  });

  group('PostScript driver', () {
    test('produces a valid image whose data decodes back to the page', () {
      const d = PostScriptDriver();
      const c = JobConfig(paper: PaperSize.letter, pjl: false);
      final head = latin1.decode(d.beginJob(c));
      expect(head, startsWith('%!PS-Adobe-3.0'));
      expect(head, contains('<< /PageSize [612 792] >> setpagedevice'));
      final page = d.encodePage(testPage(PaperSize.letter), c, 0);
      final s = latin1.decode(page);
      expect(s, contains('/DeviceGray setcolorspace'));
      expect(s, contains('/Width 2550 /Height 3300'));
      expect(s, endsWith('~>\ngrestore\nshowpage\n'));
      // decode ASCII85 -> RunLength -> raw grey
      final start = s.indexOf('>> image\n') + 9;
      final end = s.indexOf('~>');
      final a85 = s.substring(start, end).replaceAll('\n', '');
      final bytes = <int>[];
      var group = <int>[];
      for (final ch in a85.codeUnits) {
        if (ch == 0x7a) {
          bytes.addAll([0, 0, 0, 0]);
          continue;
        }
        group.add(ch - 33);
        if (group.length == 5) {
          var v = 0;
          for (final g in group) {
            v = v * 85 + g;
          }
          bytes.addAll([(v >> 24) & 255, (v >> 16) & 255, (v >> 8) & 255, v & 255]);
          group = [];
        }
      }
      if (group.isNotEmpty) {
        final n = group.length;
        while (group.length < 5) {
          group.add(84);
        }
        var v = 0;
        for (final g in group) {
          v = v * 85 + g;
        }
        final full = [(v >> 24) & 255, (v >> 16) & 255, (v >> 8) & 255, v & 255];
        bytes.addAll(full.take(n - 1));
      }
      final rl = Uint8List.fromList(bytes);
      expect(rl.last, 128); // RunLength EOD
      final raw = unpackBits(Uint8List.sublistView(rl, 0, rl.length - 1), 2550 * 3300);
      expect(raw[400 * 2550 + 400], lessThan(10)); // black box
      expect(raw[100 * 2550 + 2000], greaterThan(245)); // white paper
      expect(raw[(1650 + 150) * 2550 + 1200], inInclusiveRange(110, 150)); // grey band
      expect(latin1.decode(d.endJob(c, 1)), contains('%%Pages: 1'));
    });

    test('ASCII85 matches the reference encoding', () {
      final out = latin1.decode(PostScriptDriver.ascii85(Uint8List.fromList('Man is distinguished'.codeUnits)));
      expect(out.trim(), '9jqo^BlbD-BleB1DJ+*+F(f,q');
    });
  });

  group('Canon PIXMA BJ driver', () {
    /// Splits a Canon stream into (cmd, args) for ESC ( commands and raster blocks.
    List<(int, Uint8List)> parse(Uint8List s) {
      final out = <(int, Uint8List)>[];
      var i = 0;
      while (i < s.length) {
        if (s[i] == 0x1b && i + 1 < s.length && s[i + 1] == 0x28) {
          final cmd = s[i + 2];
          final len = s[i + 3] | (s[i + 4] << 8);
          out.add((cmd, Uint8List.sublistView(s, i + 5, i + 5 + len)));
          i += 5 + len;
        } else {
          out.add((s[i], Uint8List(0)));
          i++;
        }
      }
      return out;
    }

    test('A4 colour page: commands, geometry and raster planes', () {
      const d = CanonBjDriver();
      const c = JobConfig(paper: PaperSize.a4, color: true);
      final begin = d.beginJob(c);
      expect(latin1.decode(begin), contains('BJLSTART\nControlMode=Common\nSetSilent=OFF\nBJLEND\n'));
      expect(begin.sublist(begin.length - 7), [0x1b, 0x5b, 0x4b, 0x02, 0x00, 0x00, 0x0f]);
      final page = d.encodePage(testPage(PaperSize.a4), c, 0);
      final cmds = parse(page);
      final order = cmds.where((e) => e.$1 != 0x46).map((e) => String.fromCharCode(e.$1)).take(12).join();
      expect(order, 'bqdtcpPTlIJL');
      Uint8List arg(int cmd) => cmds.firstWhere((e) => e.$1 == cmd).$2;
      expect(arg(0x64), [0x02, 0x58, 0x02, 0x58]); // 600 x 600
      final t = arg(0x74);
      expect(t.length, 42);
      expect(t.sublist(0, 15), [0x80, 0x80, 0x01, 2, 0, 3, 2, 0, 3, 1, 0, 2, 1, 0, 2]);
      expect(arg(0x63), [0x30, 0x00, 0x02]);
      final pm = ByteData.sublistView(arg(0x70));
      expect(arg(0x70).length, 46);
      expect(pm.getUint16(0), 682); // printable length
      expect(pm.getUint16(4), 480); // printable width
      expect(pm.getUint16(12), 600);
      expect(pm.getUint32(14), 83);
      expect(pm.getUint32(18), 75);
      expect(pm.getUint32(22), 4791);
      expect(pm.getUint32(26), 6816);
      expect(pm.getUint32(38), 4961);
      expect(pm.getUint32(42), 7016);
      expect(arg(0x50), [0x00, 0x03, 0x00, 0x00]);
      expect(arg(0x54), [0x03, 0x04, 0x04]);
      expect(arg(0x6c), [0x34, 0x00]);
      expect(arg(0x49), [0x01]);
      expect(arg(0x4a), [16]);
      expect(arg(0x4c), 'CMYK'.codeUnits);
      expect(page.sublist(page.length - 7), [0x0c, 0x1b, 0x28, 0x62, 0x01, 0x00, 0x00]);
      expect(d.endJob(c, 1), [0x1b, 0x40]);

      // Decode the ESC ( F blocks: per block, channels in order C M Y K, 16 lines each.
      final a = CanonBjDriver.area(PaperSize.a4);
      final bpl = [(a.wDots * 2 + 7) >> 3, (a.wDots * 2 + 7) >> 3, (a.wDots + 7) >> 3, (a.wDots + 7) >> 3];
      final planes = List.generate(4, (_) => <Uint8List>[]);
      final blocks = cmds.where((e) => e.$1 == 0x46).map((e) => e.$2).toList();
      expect(blocks.length % 4, 0);
      for (var b = 0; b < blocks.length; b++) {
        final ch = b % 4;
        final data = blocks[b];
        var i = 0;
        var lines = 0;
        while (i < data.length) {
          // one line: PackBits records until a 0x80 terminator
          final line = BytesBuilder();
          while (data[i] != 0x80) {
            final n = data[i++];
            if (n < 128) {
              line.add(data.sublist(i, i + n + 1));
              i += n + 1;
            } else {
              line.add(List.filled(257 - n, data[i]));
              i++;
            }
          }
          i++; // terminator
          final bytes = line.toBytes();
          planes[ch].add(bytes.isEmpty ? Uint8List(bpl[ch]) : bytes);
          if (bytes.isNotEmpty) expect(bytes.length, bpl[ch]);
          lines++;
        }
        expect(lines, 16);
      }
      expect(planes[3].length, greaterThanOrEqualTo(a.hDots));
      int k(int x, int y) => (planes[3][y][x >> 3] >> (7 - (x & 7))) & 1;
      int cyan(int x, int y) => (planes[0][y][x >> 2] >> (6 - ((x & 3) << 1))) & 3;
      int magenta(int x, int y) => (planes[1][y][x >> 2] >> (6 - ((x & 3) << 1))) & 3;
      int yellow(int x, int y) => (planes[2][y][x >> 3] >> (7 - (x & 7))) & 1;
      // black box at 300 dpi (300..w/2, 300..h/4) -> 600 dpi minus borders (83, 75)
      expect(k(1000, 900), 1);
      expect(cyan(1000, 900), 0);
      // red box: magenta + yellow, no cyan / black
      expect(magenta(3500, 900), 2);
      expect(yellow(3500, 900), 1);
      expect(cyan(3500, 900), 0);
      expect(k(3500, 900), 0);
      // white paper: nothing
      expect(k(2000, 3000) | cyan(2000, 3000) | magenta(2000, 3000) | yellow(2000, 3000), 0);
      // grey band uses black ink only, about half the dots
      final y = (7016 / 2 + 200 - 75).round();
      var on = 0;
      for (var x = 1000; x < 3000; x++) {
        on += k(x, y);
        expect(cyan(x, y), 0);
      }
      expect(on / 2000, inInclusiveRange(0.35, 0.65));
    });

    test('black-only page uses only K', () {
      const d = CanonBjDriver();
      const c = JobConfig(paper: PaperSize.letter, color: false);
      final page = d.encodePage(testPage(PaperSize.letter), c, 0);
      final cmds = parse(page);
      Uint8List arg(int cmd) => cmds.firstWhere((e) => e.$1 == cmd).$2;
      expect(arg(0x4c), 'K'.codeUnits);
      expect(arg(0x63), [0x31, 0x00, 0x02]);
      expect(arg(0x74).sublist(0, 3), [0x80, 0x00, 0x01]);
      expect(arg(0x74).sublist(12, 15), [1, 0, 2]);
      expect(arg(0x50), [0x00, 0x0d, 0x00, 0x00]);
      final pm = ByteData.sublistView(arg(0x70));
      expect(pm.getUint32(38), 5100);
      expect(pm.getUint32(42), 6600);
    });
  });

  group('PWG raster (IPP) driver', () {
    test('header fields and line compression decode back', () {
      const d = PwgIppDriver();
      const c = JobConfig(paper: PaperSize.a4, color: false);
      expect(latin1.decode(d.beginJob(c)), 'RaS2');
      final page = d.encodePage(testPage(PaperSize.a4), c, 0);
      final h = ByteData.sublistView(page, 0, 1796);
      expect(latin1.decode(page.sublist(0, 9)), 'PwgRaster');
      expect(h.getUint32(276), 300);
      expect(h.getUint32(352), 595);
      expect(h.getUint32(356), 842);
      final w = h.getUint32(372), ht = h.getUint32(376);
      expect(w, 2480);
      expect(ht, 3508);
      expect(h.getUint32(388), 8);
      expect(h.getUint32(400), 18);
      expect(latin1.decode(page.sublist(1732, 1732 + 16)), 'iso_a4_210x297mm');
      // decode
      final img = Uint8List(w * ht);
      var p = 1796;
      var y = 0;
      while (y < ht) {
        final rep = page[p++] + 1;
        final line = Uint8List(w);
        var x = 0;
        while (x < w) {
          final n = page[p++];
          if (n == 128) {
            line.fillRange(x, w, 255);
            x = w;
          } else if (n < 128) {
            line.fillRange(x, x + n + 1, page[p++]);
            x += n + 1;
          } else {
            final cnt = 257 - n;
            line.setRange(x, x + cnt, page, p);
            p += cnt;
            x += cnt;
          }
        }
        for (var r = 0; r < rep; r++) {
          img.setRange((y + r) * w, (y + r + 1) * w, line);
        }
        y += rep;
      }
      expect(p, page.length);
      expect(img[400 * w + 400], lessThan(10));
      expect(img[100 * w + 2000], greaterThan(245));
      expect(img[(1754 + 150) * w + 1200], inInclusiveRange(110, 150));
    });
  });

  group('IPP encoding', () {
    test('Get-Printer-Attributes request bytes', () {
      final r = getPrinterAttributesRequest(7).encode();
      expect(r.sublist(0, 8), [2, 0, 0, 0x0b, 0, 0, 0, 7]);
      expect(r[8], IppTag.operationAttributes);
      expect(r[9], IppTag.charset);
      expect(latin1.decode(r), contains('attributes-charset'));
      expect(latin1.decode(r), contains('document-format-supported'));
      expect(r.last, IppTag.endOfAttributes);
    });

    test('decodes a printer attributes response', () {
      final req = IppRequest(0, 1)
        ..add(IppTag.printerAttributes, IppTag.mimeMediaType, 'document-format-supported',
            <Object>['application/pdf', 'image/pwg-raster', 'image/jpeg'])
        ..add(IppTag.printerAttributes, IppTag.boolean, 'color-supported', true)
        ..add(IppTag.printerAttributes, IppTag.textWithoutLanguage, 'printer-make-and-model', 'HP DeskJet 2700')
        ..add(IppTag.printerAttributes, IppTag.enumValue, 'printer-state', 3);
      final bytes = req.encode();
      // turn the request into a "response" (status 0 = successful-ok)
      bytes[2] = 0;
      bytes[3] = 0;
      final resp = IppResponse.decode(bytes);
      expect(resp.ok, isTrue);
      final info = IppPrinterInfo.from(resp);
      expect(info.formats, ['application/pdf', 'image/pwg-raster', 'image/jpeg']);
      expect(info.colorSupported, isTrue);
      expect(info.makeModel, 'HP DeskJet 2700');
      expect(info.bestFormat, 'image/pwg-raster');
    });

    test('HTTP head carries the content length', () {
      expect(latin1.decode(httpPostHead(1234)), contains('Content-Length: 1234\r\n'));
      expect(latin1.decode(httpPostHead(1)), startsWith('POST /ipp/print HTTP/1.1\r\n'));
    });
  });
}
