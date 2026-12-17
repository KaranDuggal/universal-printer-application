import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:myprinter/services/pwg_batcher.dart';
import 'package:myprinter/services/pwg_encoder.dart';

bool _hasTool(String tool) {
  try {
    return Process.runSync('which', [tool]).exitCode == 0;
  } catch (_) {
    return false;
  }
}

int _be32(Uint8List bytes, int offset) =>
    (bytes[offset] << 24) |
    (bytes[offset + 1] << 16) |
    (bytes[offset + 2] << 8) |
    bytes[offset + 3];

/// Decodes the first byte of every row of each page in a PWG file.
List<List<int>> _pageFirstBytes(Uint8List pwg, int width, int height) {
  final rowBytes = width;
  final pages = <List<int>>[];
  var pos = 4;
  while (pos < pwg.length) {
    // TotalPageCount is at header offset 452.
    expect(String.fromCharCodes(pwg, pos, pos + 9), 'PwgRaster');
    pos += 1796;
    final rows = <int>[];
    while (rows.length < height) {
      final repeat = pwg[pos++] + 1;
      var bytes = <int>[];
      while (bytes.length < rowBytes) {
        final control = pwg[pos++];
        if (control < 0x80) {
          final value = pwg[pos++];
          for (var i = 0; i <= control; i++) {
            bytes.add(value);
          }
        } else if (control > 0x80) {
          final count = 257 - control;
          bytes.addAll(pwg.sublist(pos, pos + count));
          pos += count;
        }
      }
      for (var i = 0; i < repeat; i++) {
        rows.add(bytes.first);
      }
    }
    pages.add(rows);
  }
  return pages;
}

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('pwg_batcher_test_');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('splits pages into batches that each start with a sync word', () async {
    final files = <File>[];
    for (var i = 0; i < 5; i++) {
      final file = File('${dir.path}/p$i.raw');
      // Uniform page: value encodes the original page index.
      file.writeAsBytesSync(List<int>.filled(4 * 3, 10 + i));
      files.add(file);
    }
    final pwg = File('${dir.path}/job.pwg');
    await PwgEncoder.encodeRawPages(
      pages: [
        for (final file in files)
          PwgRawPage(file: file, width: 4, height: 3),
      ],
      dpi: 300,
      pageWidthPt: 595,
      pageHeightPt: 842,
      grayscale: true,
      output: pwg,
    );

    final batches = await PwgBatcher.split(
      source: pwg,
      workDir: dir,
      maxPages: 2,
      maxBytes: 1024 * 1024,
    );

    expect(batches.map((b) => b.pageCount), [2, 2, 1]);
    expect(batches.map((b) => b.startPageIndex), [0, 2, 4]);

    var seenValues = <int>[];
    for (final batch in batches) {
      final bytes = await batch.file.readAsBytes();
      expect(String.fromCharCodes(bytes.sublist(0, 4)), 'RaS2');
      expect(_be32(bytes, 4 + 452), batch.pageCount);
      final pages = _pageFirstBytes(bytes, 4, 3);
      expect(pages.length, batch.pageCount);
      for (final rows in pages) {
        expect(rows.length, 3);
        expect(rows.toSet().length, 1);
        seenValues.add(rows.first);
      }
    }
    expect(seenValues, [10, 11, 12, 13, 14]);
  });

  test('splits by encoded size when a page budget is exceeded', () async {
    final files = <File>[];
    for (var i = 0; i < 3; i++) {
      final file = File('${dir.path}/s$i.raw');
      file.writeAsBytesSync(List<int>.filled(4 * 2, 50 + i));
      files.add(file);
    }
    final pwg = File('${dir.path}/job.pwg');
    await PwgEncoder.encodeRawPages(
      pages: [
        for (final file in files)
          PwgRawPage(file: file, width: 4, height: 2),
      ],
      dpi: 300,
      pageWidthPt: 595,
      pageHeightPt: 842,
      grayscale: true,
      output: pwg,
    );

    // Smaller than two encoded pages, so each batch holds one page.
    final batches = await PwgBatcher.split(
      source: pwg,
      workDir: dir,
      maxPages: 100,
      maxBytes: 2500,
    );
    expect(batches.map((b) => b.pageCount), [1, 1, 1]);
    expect(batches.map((b) => b.startPageIndex), [0, 1, 2]);
  });

  test('keeps a small job as the original single file', () async {
    final file = File('${dir.path}/one.raw')
      ..writeAsBytesSync(List<int>.filled(4 * 2, 1));
    final pwg = File('${dir.path}/job.pwg');
    await PwgEncoder.encodeRawPages(
      pages: [PwgRawPage(file: file, width: 4, height: 2)],
      dpi: 300,
      pageWidthPt: 595,
      pageHeightPt: 842,
      grayscale: true,
      output: pwg,
    );
    final batches = await PwgBatcher.split(
      source: pwg,
      workDir: dir,
      maxPages: 2,
      maxBytes: 1024 * 1024,
    );
    expect(batches.length, 1);
    expect(batches.single.file.path, pwg.path);
    expect(batches.single.pageCount, 1);
  });

  test('parses Ghostscript pwgraster output', () async {
    if (!_hasTool('gs')) {
      markTestSkipped('Ghostscript not installed');
      return;
    }
    final pdf = File('${dir.path}/sample.pdf');
    final make = Process.runSync('gs', [
      '-q',
      '-dBATCH',
      '-dNOPAUSE',
      '-sDEVICE=pdfwrite',
      '-sOutputFile=${pdf.path}',
      '-c',
      '/Helvetica findfont 24 scalefont setfont '
          '72 720 moveto (One) show showpage '
          '72 720 moveto (Two) show showpage '
          '72 720 moveto (Three) show showpage',
    ]);
    expect(make.exitCode, 0, reason: '${make.stderr}');

    final gsPwg = File('${dir.path}/gs.pwg');
    final convert = Process.runSync('gs', [
      '-q',
      '-dBATCH',
      '-dNOPAUSE',
      '-sDEVICE=pwgraster',
      '-r72',
      '-o',
      gsPwg.path,
      pdf.path,
    ]);
    expect(convert.exitCode, 0, reason: '${convert.stderr}');

    final batches = await PwgBatcher.split(
      source: gsPwg,
      workDir: dir,
      maxPages: 1,
      maxBytes: 1024 * 1024,
    );
    expect(batches.length, 3);
    for (final batch in batches) {
      final bytes = await batch.file.readAsBytes();
      expect(String.fromCharCodes(bytes.sublist(0, 4)), 'RaS2');
      expect(_be32(bytes, 4 + 452), 1);
    }
  });
}
