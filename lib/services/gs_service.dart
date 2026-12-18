import 'dart:io';

import '../models/print_options.dart';
import 'pwg_encoder.dart';
import 'render_result.dart';

/// Uses Ghostscript + poppler (pdfseparate/pdfunite/pdfinfo/pdftoppm) to turn
/// a PDF into a PWG raster stream in the exact page order we want.
class GhostscriptService {
  /// PostScript `EndPage` hook that stamps `Page N` 20 pt from the right and
  /// bottom edges of every page. The first operand is the number of pages
  /// already output; only reason `0` (a real `showpage`) should produce a
  /// page, otherwise pdfwrite emits blanks for its internal end-page probes.
  static const String _pageNumberPostScript =
      '<</EndPage { dup 0 eq { pop 1 add 10 string cvs gsave '
      '/Helvetica findfont 9 scalefont setfont '
      '(Page ) stringwidth pop 2 copy pop stringwidth pop add '
      'currentpagedevice /PageSize get 0 get exch sub 20 sub 20 moveto '
      '(Page ) show show grestore true } '
      '{ pop pop false } ifelse }>> setpagedevice';

  static const List<String> _toolNames = [
    'gs',
    'pdfinfo',
    'pdfseparate',
    'pdfunite',
    'pdftoppm',
  ];

  static Future<Map<String, bool>> checkTools() async {
    final result = <String, bool>{};
    for (final tool in _toolNames) {
      result[tool] = await _isAvailable(tool);
    }
    return result;
  }

  static Future<bool> _isAvailable(String tool) async {
    if (_bundledExecutable(tool) != null) return true;
    for (final candidate in _pathCandidates(tool)) {
      if (await _exists(candidate)) return true;
    }
    return false;
  }

  static Future<bool> _exists(String tool) async {
    try {
      // Windows has `where.exe`; POSIX systems use `which`.
      final r = await Process.run(Platform.isWindows ? 'where' : 'which', [
        tool,
      ]);
      return r.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  /// Ghostscript installs `gswin64c.exe` / `gswin32c.exe` on Windows while
  /// Linux and macOS use `gs`.
  static List<String> _pathCandidates(String tool) {
    if (tool != 'gs') return [tool];
    return Platform.isWindows
        ? const ['gswin64c', 'gswin32c', 'gs']
        : const ['gs'];
  }

  /// Portable builds can ship Ghostscript and Poppler next to the executable
  /// in a `tools` folder (used by the Windows release artifact). Returns the
  /// path to that bundled tool, or null when not present.
  static String? _bundledExecutable(String tool) {
    final sep = Platform.pathSeparator;
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final toolsDir = '$exeDir${sep}tools';
    final ext = Platform.isWindows ? '.exe' : '';

    final List<String> candidates;
    if (tool == 'gs') {
      candidates = [
        '$toolsDir${sep}gs${sep}bin${sep}gswin64c$ext',
        '$toolsDir${sep}gs${sep}bin${sep}gswin32c$ext',
        '$toolsDir${sep}gs${sep}bin${sep}gs$ext',
      ];
    } else {
      candidates = [
        '$toolsDir${sep}poppler${sep}bin$sep$tool$ext',
        '$toolsDir${sep}poppler${sep}Library${sep}bin$sep$tool$ext',
      ];
    }
    for (final path in candidates) {
      if (File(path).existsSync()) return path;
    }
    return null;
  }

  static final Map<String, String> _resolvedPaths = {};

  /// Resolves the executable once, preferring the bundled copy and then PATH.
  static Future<String> _resolve(String tool) async {
    final cached = _resolvedPaths[tool];
    if (cached != null) return cached;

    final bundled = _bundledExecutable(tool);
    if (bundled != null) return _resolvedPaths[tool] = bundled;

    final candidates = _pathCandidates(tool);
    for (final candidate in candidates) {
      if (await _exists(candidate)) {
        return _resolvedPaths[tool] = candidate;
      }
    }
    return _resolvedPaths[tool] = candidates.last;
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
    final r = await Process.run(await _resolve('pdfinfo'), [pdf.path]);
    if (r.exitCode != 0) {
      throw Exception('Could not read PDF: ${_clean(r.stderr)}');
    }
    final match = RegExp(
      r'^Pages:\s+(\d+)',
      multiLine: true,
    ).firstMatch(r.stdout as String);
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
    if (options.pageNumbers) {
      // Stamp before reordering so the number is the original document page
      // number even when only odd/even/filtered pages are printed.
      onStage('Adding page numbers...');
      source = await stampPageNumbers(inputPdf, workDir);
    }
    if (!_isIdentity(order)) {
      source = await _reorder(source, order, workDir);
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

      final r = await Process.run(await _resolve('gs'), args);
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

      final r = await Process.run(await _resolve('gs'), args);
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
    final separate = await Process.run(await _resolve('pdfseparate'), [
      input.path,
      '${workDir.path}/src-%d.pdf',
    ]);
    if (separate.exitCode != 0) {
      throw Exception('Could not split PDF: ${_clean(separate.stderr)}');
    }

    final parts = [for (final page in order) '${workDir.path}/src-$page.pdf'];
    final missing = parts.where((p) => !File(p).existsSync()).toList();
    if (missing.isNotEmpty) {
      throw Exception('Missing pages after split: ${missing.length}');
    }

    final out = File('${workDir.path}/ordered.pdf');
    final unite = await Process.run(await _resolve('pdfunite'), [
      ...parts,
      out.path,
    ]);
    if (unite.exitCode != 0) {
      throw Exception('Could not reassemble PDF: ${_clean(unite.stderr)}');
    }
    return out;
  }

  /// Returns a copy of [inputPdf] with `Page N` stamped at the bottom-right
  /// of every page (N = original document page number).
  static Future<File> stampPageNumbers(File inputPdf, Directory workDir) async {
    final out = File('${workDir.path}/numbered.pdf');
    final r = await Process.run(await _resolve('gs'), [
      '-q',
      '-dBATCH',
      '-dNOPAUSE',
      '-dSAFER',
      '-sDEVICE=pdfwrite',
      '-sOutputFile=${out.path}',
      '-c',
      _pageNumberPostScript,
      '-f',
      inputPdf.path,
    ]);
    if (r.exitCode != 0 || !await out.exists()) {
      throw Exception('Adding page numbers failed: ${_clean(r.stderr)}');
    }
    return out;
  }

  static Future<File?> preview(
    File inputPdf,
    Directory workDir, {
    int page = 1,
    int dpi = 70,
    bool pageNumbers = false,
  }) async {
    var source = inputPdf;
    if (pageNumbers) {
      source = await stampPageNumbers(inputPdf, workDir);
    }
    final prefix = '${workDir.path}/preview';
    final r = await Process.run(await _resolve('pdftoppm'), [
      '-png',
      '-singlefile',
      '-f',
      '$page',
      '-l',
      '$page',
      '-r',
      '$dpi',
      source.path,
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
