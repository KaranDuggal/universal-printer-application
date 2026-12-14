import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:myprinter/services/pwg_encoder.dart';

/// Decodes one PWG page starting at [start] (the page header's first byte).
/// Returns the decoded rows and the offset just past the page's bitmap.
(List<Uint8List>, int) _decodePage(
  Uint8List pwg,
  int start,
  int width,
  int height,
) {
  final rowBytes = width * 3;
  var pos = start + 1796;
  final rows = <Uint8List>[];

  while (rows.length < height) {
    final repeat = pwg[pos++] + 1;
    final row = Uint8List(rowBytes);
    var filled = 0;

    while (filled < rowBytes) {
      final control = pwg[pos++];
      if (control == 0x80) {
        while (filled < rowBytes) {
          row[filled++] = 0xff;
        }
      } else if (control & 0x80 != 0) {
        final count = (257 - control) * 3;
        for (var i = 0; i < count; i++) {
          row[filled++] = pwg[pos++];
        }
      } else {
        final count = control + 1;
        final r = pwg[pos++];
        final g = pwg[pos++];
        final b = pwg[pos++];
        for (var i = 0; i < count; i++) {
          row[filled++] = r;
          row[filled++] = g;
          row[filled++] = b;
        }
      }
    }

    for (var i = 0; i < repeat; i++) {
      rows.add(Uint8List.fromList(row));
    }
  }

  return (rows, pos);
}

/// Decodes a single-page file (sync word + one page).
List<Uint8List> _decode(Uint8List pwg, int width, int height) =>
    _decodePage(pwg, 4, width, height).$1;

Future<PpmImage> _ppm(
  Directory dir,
  Uint8List pixels,
  int width,
  int height,
) async {
  final file = File('${dir.path}/test.ppm');
  final header = 'P6\n$width $height\n255\n';
  await file.writeAsBytes([
    ...header.codeUnits,
    ...pixels,
  ]);
  return PpmImage.read(file);
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pwg_test_');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('encodes a valid sRGB PWG header', () async {
    final pixels = Uint8List.fromList([
      255, 255, 255,
      255, 255, 255,
      255, 255, 255,
      255, 255, 255,
    ]);
    final ppm = await _ppm(dir, pixels, 4, 1);
    expect(ppm.width, 4);
    expect(ppm.height, 1);
    expect(ppm.pixels.length, 12);

    final out = File('${dir.path}/out.pwg');
    await PwgEncoder.encodePpmPages(
      pages: [File('${dir.path}/test.ppm')],
      dpi: 300,
      pageWidthPt: 595,
      pageHeightPt: 842,
      output: out,
    );

    final bytes = await out.readAsBytes();
    int be32(int offset) {
      final at = 4 + offset;
      return (bytes[at] << 24) |
          (bytes[at + 1] << 16) |
          (bytes[at + 2] << 8) |
          bytes[at + 3];
    }

    expect(String.fromCharCodes(bytes.sublist(0, 4)), 'RaS2');
    expect(String.fromCharCodes(bytes.sublist(4, 13)), 'PwgRaster');
    expect(be32(276), 300); // HWResolution[0]
    expect(be32(280), 300); // HWResolution[1]
    expect(be32(352), 595); // PageSize[0]
    expect(be32(356), 842); // PageSize[1]
    expect(be32(372), 4); // cupsWidth
    expect(be32(376), 1); // cupsHeight
    expect(be32(384), 8); // bits per colour
    expect(be32(388), 24); // bits per pixel
    expect(be32(392), 12); // bytes per line
    expect(be32(400), 19); // sRGB
    expect(be32(420), 3); // colours
  });

  test('round-trips colours through RLE', () async {
    // Row 0: white, red, green, blue
    // Row 1: same as row 0 -> exercises row-repeat compression
    // Row 2: four identical grey pixels -> exercises pixel-run compression
    final pixels = Uint8List.fromList([
      255, 255, 255, 255, 0, 0, 0, 255, 0, 0, 0, 255,
      255, 255, 255, 255, 0, 0, 0, 255, 0, 0, 0, 255,
      128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128,
    ]);
    await _ppm(dir, pixels, 4, 3);

    final out = File('${dir.path}/out.pwg');
    await PwgEncoder.encodePpmPages(
      pages: [File('${dir.path}/test.ppm')],
      dpi: 300,
      pageWidthPt: 595,
      pageHeightPt: 842,
      output: out,
    );

    final decoded = _decode(await out.readAsBytes(), 4, 3);
    expect(decoded.length, 3);
    for (var row = 0; row < 3; row++) {
      expect(
        decoded[row],
        pixels.sublist(row * 12, row * 12 + 12),
        reason: 'row $row should survive the round trip',
      );
    }
  });

  test('handles a one-pixel-wide page', () async {
    final pixels = Uint8List.fromList([
      10, 20, 30,
      10, 20, 30,
      0, 0, 0,
    ]);
    await _ppm(dir, pixels, 1, 3);

    final out = File('${dir.path}/out.pwg');
    await PwgEncoder.encodePpmPages(
      pages: [File('${dir.path}/test.ppm')],
      dpi: 300,
      pageWidthPt: 595,
      pageHeightPt: 842,
      output: out,
    );

    final decoded = _decode(await out.readAsBytes(), 1, 3);
    expect(decoded[0], [10, 20, 30]);
    expect(decoded[1], [10, 20, 30]);
    expect(decoded[2], [0, 0, 0]);
  });

  test('writes one sync word followed by every page', () async {
    final page1 = Uint8List.fromList([255, 0, 0, 255, 0, 0, 255, 0, 0, 255, 0, 0]);
    final page2 = Uint8List.fromList([0, 0, 255, 0, 0, 255, 0, 0, 255, 0, 0, 255]);
    final file1 = File('${dir.path}/page1.ppm');
    final file2 = File('${dir.path}/page2.ppm');
    await _ppm(dir, page1, 4, 1);
    await File('${dir.path}/test.ppm').rename(file1.path);
    await _ppm(dir, page2, 4, 1);
    await File('${dir.path}/test.ppm').rename(file2.path);

    final out = File('${dir.path}/out.pwg');
    await PwgEncoder.encodePpmPages(
      pages: [file1, file2],
      dpi: 300,
      pageWidthPt: 595,
      pageHeightPt: 842,
      output: out,
    );

    final bytes = await out.readAsBytes();
    // A single sync word for the whole file, not one per page.
    expect('RaS2'.allMatches(String.fromCharCodes(bytes)).length, 1);
    expect(String.fromCharCodes(bytes.sublist(0, 4)), 'RaS2');

    // TotalPageCount at header offset 452.
    int be32(int at) =>
        (bytes[at] << 24) | (bytes[at + 1] << 16) | (bytes[at + 2] << 8) |
        bytes[at + 3];
    expect(be32(4 + 452), 2);

    // Ubuntu's pwgtopdf/CUPS reader walks pages by header, not sync: page 2
    // must start with a bare "PwgRaster" header right after page 1's rows.
    final (rows1, end1) = _decodePage(bytes, 4, 4, 1);
    expect(rows1.single, page1);
    expect(String.fromCharCodes(bytes.sublist(end1, end1 + 9)), 'PwgRaster');

    final (rows2, end2) = _decodePage(bytes, end1, 4, 1);
    expect(rows2.single, page2);
    expect(end2, bytes.length);
  });

  test('rejects a non-PPM file', () async {
    final file = File('${dir.path}/bad.ppm')..writeAsStringSync('not an image');
    expect(() => PpmImage.read(file), throwsException);
  });
}
