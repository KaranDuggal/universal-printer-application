import 'dart:io';

import '../models/print_options.dart';
import 'pwg_encoder.dart';

class RenderResult {
  RenderResult({
    required this.pwgFile,
    required this.pageCount,
    required this.order,
    required this.workDir,
  });

  final File pwgFile;
  final int pageCount;
  final List<int> order;
  final Directory workDir;
}

/// Uses Ghostscript + poppler (pdfseparate/pdfunite/pdfinfo/pdftoppm) to turn
/// a PDF into a PWG raster stream in the exact page order we want.
class GhostscriptService {
  static Future<Map<String, bool>> checkTools() async {
    const tools = ['gs', 'pdfinfo', 'pdfseparate', 'pdfunite', 'pdftoppm'];
    final result = <String, bool>{};
    for (final tool in tools) {
      result[tool] = await _exists(tool);
    }
    return result;
  }

  static Future<bool> _exists(String tool) async {
    try {
      final r = await Process.run('which', [tool]);
      return r.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  static Directory createWorkDir() {
    final dir = Directory(
      '${Directory.systemTemp.path}/myprinter_'
      '${DateTime.now().microsecondsSinceEpoch}',
    );
    dir.createSync(recursive: true);
    return dir;
  }

  static Future<void> disposeWorkDir(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {
      // Best effort.
    }
  }

  static Future<int> pageCount(File pdf) async {
    final r = await Process.run('pdfinfo', [pdf.path]);
    if (r.exitCode != 0) {
      throw Exception('Could not read PDF: ${_clean(r.stderr)}');
    }
    final match = RegExp(r'^Pages:\s+(\d+)', multiLine: true)
        .firstMatch(r.stdout as String);
    if (match == null) {
      throw Exception('Could not determine page count');
    }
    return int.parse(match.group(1)!);
  }

  static Future<RenderResult> render({
    required File inputPdf,
    required PrintOptions options,
    required Directory workDir,
    required void Function(String stage) onStage,
    Set<int>? selectedPages,
  }) async {
    final total = await pageCount(inputPdf);
    if (total <= 0) {
      throw Exception('PDF has no pages');
    }

    final order = selectedPages == null
        ? options.resolvePageOrder(total)
        : options.orderFor(
            selectedPages.where((page) => page <= total).toSet(),
          );
    if (order.isEmpty) {
      throw Exception('No pages selected');
    }

    onStage('Preparing pages...');
    var source = inputPdf;
    if (!_isIdentity(order)) {
      source = await _reorder(inputPdf, order, workDir);
    }

    onStage('Rendering ${order.length} page(s) at ${options.dpi} dpi...');
    final out = File('${workDir.path}/job.pwg');
    final grayscale = options.colorMode == ColorMode.monochrome;

    if (grayscale) {
      // Ghostscript's pwgraster device is 1-bit black only. That is fine for
      // Black & White and keeps the upload small.
      final args = <String>[
        '-q',
        '-dNOPAUSE',
        '-dBATCH',
        '-dSAFER',
        '-sDEVICE=pwgraster',
        '-r${options.dpi}',
        '-dDEVICEWIDTHPOINTS=${options.paper.widthPt.round()}',
        '-dDEVICEHEIGHTPOINTS=${options.paper.heightPt.round()}',
        '-dFIXEDMEDIA',
        '-dPDFFitPage',
        '-o',
        out.path,
        source.path,
      ];

      final r = await Process.run('gs', args);
      if (r.exitCode != 0 || !await out.exists()) {
        throw Exception('Rendering failed: ${_clean(r.stderr)}');
      }
    } else {
      // Colour needs real RGB pixels. The pwgraster device ignores colour
      // options and always emits 1-bit black, so rasterise to PPM and wrap
      // the pages as srgb_8 PWG Raster ourselves.
      final pattern = '${workDir.path}/page-%d.ppm';
      final args = <String>[
        '-q',
        '-dNOPAUSE',
        '-dBATCH',
        '-dSAFER',
        '-sDEVICE=ppmraw',
        '-r${options.dpi}',
        '-dDEVICEWIDTHPOINTS=${options.paper.widthPt.round()}',
        '-dDEVICEHEIGHTPOINTS=${options.paper.heightPt.round()}',
        '-dFIXEDMEDIA',
        '-dPDFFitPage',
        '-o',
        pattern,
        source.path,
      ];

      final r = await Process.run('gs', args);
      if (r.exitCode != 0) {
        throw Exception('Rendering failed: ${_clean(r.stderr)}');
      }

      final pages = <File>[];
      for (var page = 1; page <= order.length; page++) {
        final file = File('${workDir.path}/page-$page.ppm');
        if (!await file.exists()) {
          throw Exception('Rendering produced no page $page');
        }
        pages.add(file);
      }

      onStage('Encoding ${pages.length} colour page(s)...');
      await PwgEncoder.encodePpmPages(
        pages: pages,
        dpi: options.dpi,
        pageWidthPt: options.paper.widthPt.round(),
        pageHeightPt: options.paper.heightPt.round(),
        output: out,
      );

      for (final page in pages) {
        try {
          await page.delete();
        } catch (_) {
          // Best effort: the work directory is removed anyway.
        }
      }
    }

    final size = await out.length();
    if (size == 0) {
      throw Exception('Rendering produced an empty document');
    }

    return RenderResult(
      pwgFile: out,
      pageCount: order.length,
      order: order,
      workDir: workDir,
    );
  }

  static Future<File> _reorder(
    File input,
    List<int> order,
    Directory workDir,
  ) async {
    final separate = await Process.run('pdfseparate', [
      input.path,
      '${workDir.path}/src-%d.pdf',
    ]);
    if (separate.exitCode != 0) {
      throw Exception('Could not split PDF: ${_clean(separate.stderr)}');
    }

    final parts = [
      for (final page in order) '${workDir.path}/src-$page.pdf',
    ];
    final missing = parts.where((p) => !File(p).existsSync()).toList();
    if (missing.isNotEmpty) {
      throw Exception('Missing pages after split: ${missing.length}');
    }

    final out = File('${workDir.path}/ordered.pdf');
    final unite = await Process.run('pdfunite', [...parts, out.path]);
    if (unite.exitCode != 0) {
      throw Exception('Could not reassemble PDF: ${_clean(unite.stderr)}');
    }
    return out;
  }

  static Future<File?> preview(
    File inputPdf,
    Directory workDir, {
    int page = 1,
    int dpi = 70,
  }) async {
    final prefix = '${workDir.path}/preview';
    final r = await Process.run('pdftoppm', [
      '-png',
      '-singlefile',
      '-f',
      '$page',
      '-l',
      '$page',
      '-r',
      '$dpi',
      inputPdf.path,
      prefix,
    ]);
    if (r.exitCode != 0) return null;
    final file = File('$prefix.png');
    return await file.exists() ? file : null;
  }

  static bool _isIdentity(List<int> order) {
    for (var i = 0; i < order.length; i++) {
      if (order[i] != i + 1) return false;
    }
    return true;
  }

  static String _clean(Object? stderr) {
    final text = (stderr ?? '').toString().trim();
    return text.isEmpty ? 'unknown error' : text;
  }
}
