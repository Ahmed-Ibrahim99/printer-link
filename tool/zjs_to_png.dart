// Decodes a ZjStream print job (as sent to the printer) back into images.
//
//   dart run tool/zjs_to_png.dart job.zjs [outdir]
//
// Prints the PJL header and every page's items, then writes page_N.png
// (downscaled 4x) so the exact output sent to the printer can be inspected.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../test/support/jbig_decoder.dart';

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('usage: dart run tool/zjs_to_png.dart job.zjs [outdir]');
    exit(64);
  }
  final job = File(args[0]).readAsBytesSync();
  final out = Directory(args.length > 1 ? args[1] : 'build/decoded')..createSync(recursive: true);
  var p = _indexOf(job, ascii.encode('JZJZ'));
  if (p < 0) throw const FormatException('not a ZjStream job (no JZJZ)');
  stdout.writeln('PJL header:\n${latin1.decode(job.sublist(0, p)).replaceAll('\x1b', '<ESC>').replaceAll('\x00', '<NUL>')}');
  p += 4;
  var page = 0;
  BytesBuilder? bie;
  while (p < job.length) {
    final bd = ByteData.sublistView(job, p, p + 16);
    final size = bd.getUint32(0);
    final type = bd.getUint32(4);
    final items = bd.getUint32(8);
    if (bd.getUint16(14) != 0x5a5a) throw FormatException('bad signature at $p');
    final payload = Uint8List.sublistView(job, p + 16, p + size);
    switch (type) {
      case 0 || 2:
        final m = <int, int>{};
        final pd = ByteData.sublistView(payload);
        for (var i = 0; i < items; i++) {
          m[pd.getUint16(i * 12 + 4)] = pd.getUint32(i * 12 + 8);
        }
        stdout.writeln('${type == 0 ? 'START_DOC' : 'START_PAGE'} items: $m');
        if (type == 2) bie = BytesBuilder();
      case 4 || 5:
        bie!.add(payload);
      case 6:
        var data = bie!.toBytes();
        var end = data.length;
        while (end > 22 && !(data[end - 2] == 0xff && data[end - 1] == 0x02)) {
          end--;
        }
        data = Uint8List.sublistView(data, 0, end);
        final mono = decodeBie(data);
        page++;
        final w = mono.width ~/ 4, h = mono.height ~/ 4;
        final im = img.Image(width: w, height: h, numChannels: 1);
        for (var y = 0; y < h; y++) {
          for (var x = 0; x < w; x++) {
            var black = 0;
            for (var dy = 0; dy < 4; dy++) {
              for (var dx = 0; dx < 4; dx++) {
                if (mono.get(x * 4 + dx, y * 4 + dy)) black++;
              }
            }
            final v = 255 - black * 255 ~/ 16;
            im.setPixelRgb(x, y, v, v, v);
          }
        }
        File('${out.path}/page_$page.png').writeAsBytesSync(img.encodePng(im));
        stdout.writeln('  page $page: ${mono.width}x${mono.height}, ${(mono.countBlack() * 100 / (mono.width * mono.height)).toStringAsFixed(2)}% ink -> ${out.path}/page_$page.png');
      case 1:
        stdout.writeln('END_DOC; trailer: ${latin1.decode(job.sublist(p + size)).replaceAll('\x1b', '<ESC>')}');
        return;
    }
    p += size;
  }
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
