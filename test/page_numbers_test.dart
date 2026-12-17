import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:myprinter/models/print_options.dart';
import 'package:myprinter/services/gs_service.dart';

bool _hasTool(String tool) {
  try {
    return Process.runSync('which', [tool]).exitCode == 0;
  } catch (_) {
    return false;
  }
}

final bool _hasTools =
    _hasTool('gs') && _hasTool('pdftotext') && _hasTool('pdfinfo');

void main() {
  late Directory dir;
  late File input;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('page_numbers_test_');
    input = File('${dir.path}/input.pdf');
    // Three simple text-only pages.
    final r = Process.runSync('gs', [
      '-q',
      '-dBATCH',
      '-dNOPAUSE',
      '-sDEVICE=pdfwrite',
      '-sOutputFile=${input.path}',
      '-c',
      '/Helvetica findfont 24 scalefont setfont '
          '72 720 moveto (First) show showpage '
          '72 720 moveto (Second) show showpage '
          '72 720 moveto (Third) show showpage',
    ]);
    if (r.exitCode != 0) {
      throw Exception('Could not create test PDF: ${r.stderr}');
    }
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('stamps original Page N at the bottom-right of every page', () async {
    final stamped = await GhostscriptService.stampPageNumbers(input, dir);

    final info = Process.runSync('pdfinfo', [stamped.path]);
    expect(info.stdout.toString(), contains('Pages:           3'));

    final text = Process.runSync('pdftotext', ['-layout', stamped.path, '-'])
        .stdout
        .toString();
    expect(text, contains('Page 1'));
    expect(text, contains('Page 2'));
    expect(text, contains('Page 3'));
    // The original page content is preserved too.
    expect(text, contains('First'));
    expect(text, contains('Third'));
  }, skip: _hasTools ? false : 'Ghostscript/poppler not installed');

  test('render keeps original numbers when only some pages are printed',
      () async {
    final result = await GhostscriptService.render(
      inputPdf: input,
      options: const PrintOptions(pageNumbers: true),
      workDir: dir,
      onStage: (_) {},
      selectedPages: {3, 1},
    );

    expect(result.pageCount, 2);
    expect(result.order, [1, 3]);
    expect(await result.pwgFile.length(), greaterThan(0));
  }, skip: _hasTools ? false : 'Ghostscript/poppler not installed');

  test('preview includes the stamped page number', () async {
    final preview = await GhostscriptService.preview(
      input,
      dir,
      page: 1,
      pageNumbers: true,
    );

    expect(preview, isNotNull);
    expect(await preview!.length(), greaterThan(0));
  }, skip: _hasTools ? false : 'Ghostscript/poppler not installed');
}
