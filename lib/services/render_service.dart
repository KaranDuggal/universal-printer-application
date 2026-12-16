import 'dart:io';

import '../models/print_options.dart';
import 'android_pdf_renderer.dart';
import 'gs_service.dart';
import 'pwg_encoder.dart';
import 'render_result.dart';

/// Turns a PDF into a PWG Raster job in a chosen page order.
///
/// Desktop platforms shell out to Ghostscript and poppler. Android has no
/// external binaries, so it renders with the platform `PdfRenderer` and
/// encodes the pixels in Dart instead.
abstract class RenderBackend {
  /// True when the backend needs `gs` and poppler on `PATH`.
  bool get usesExternalTools;

  /// Human-readable name for logs and diagnostics.
  String get name;

  Future<int> pageCount(File pdf);

  Future<File?> previewPng(
    File pdf,
    Directory workDir, {
    required int page,
    required int dpi,
  });

  Future<File> renderPwg({
    required File pdf,
    required List<int> order,
    required PrintOptions options,
    required Directory workDir,
    required void Function(String stage) onStage,
  });
}

/// Shared workflow: work out the page order, then let the backend rasterise.
class RenderService {
  RenderService({RenderBackend? backend})
      : _backend = backend ?? defaultBackend();

  static RenderService? _instance;

  static RenderService get instance => _instance ??= RenderService();

  static RenderBackend defaultBackend() => Platform.isAndroid
      ? AndroidRenderBackend()
      : const DesktopRenderBackend();

  final RenderBackend _backend;

  RenderBackend get backend => _backend;

  bool get usesExternalTools => _backend.usesExternalTools;

  String get backendName => _backend.name;

  Future<int> pageCount(File pdf) => _backend.pageCount(pdf);

  Future<File?> previewPng(
    File pdf,
    Directory workDir, {
    int page = 1,
    int dpi = 70,
  }) =>
      _backend.previewPng(pdf, workDir, page: page, dpi: dpi);

  Future<RenderResult> render({
    required File inputPdf,
    required PrintOptions options,
    required Directory workDir,
    required void Function(String stage) onStage,
    Set<int>? selectedPages,
  }) async {
    final total = await _backend.pageCount(inputPdf);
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

    final pwg = await _backend.renderPwg(
      pdf: inputPdf,
      order: order,
      options: options,
      workDir: workDir,
      onStage: onStage,
    );

    final size = await pwg.length();
    if (size == 0) {
      throw Exception('Rendering produced an empty document');
    }

    return RenderResult(
      pwgFile: pwg,
      pageCount: order.length,
      order: order,
      workDir: workDir,
    );
  }
}

/// Ghostscript + poppler pipeline used on Linux, Windows and macOS.
class DesktopRenderBackend implements RenderBackend {
  const DesktopRenderBackend();

  @override
  bool get usesExternalTools => true;

  @override
  String get name => 'Ghostscript + poppler';

  @override
  Future<int> pageCount(File pdf) => GhostscriptService.pageCount(pdf);

  @override
  Future<File?> previewPng(
    File pdf,
    Directory workDir, {
    required int page,
    required int dpi,
  }) =>
      GhostscriptService.preview(pdf, workDir, page: page, dpi: dpi);

  @override
  Future<File> renderPwg({
    required File pdf,
    required List<int> order,
    required PrintOptions options,
    required Directory workDir,
    required void Function(String stage) onStage,
  }) async {
    final result = await GhostscriptService.render(
      inputPdf: pdf,
      options: options,
      workDir: workDir,
      onStage: onStage,
      selectedPages: order.toSet(),
    );
    return result.pwgFile;
  }
}

/// Android pipeline: platform PDF rendering plus the Dart PWG encoder.
class AndroidRenderBackend implements RenderBackend {
  AndroidRenderBackend({AndroidPdfRenderer? renderer})
      : _renderer = renderer ?? AndroidPdfRenderer();

  final AndroidPdfRenderer _renderer;

  @override
  bool get usesExternalTools => false;

  @override
  String get name => 'built-in Android PDF renderer';

  @override
  Future<int> pageCount(File pdf) => _renderer.pageCount(pdf);

  @override
  Future<File?> previewPng(
    File pdf,
    Directory workDir, {
    required int page,
    required int dpi,
  }) =>
      _renderer.previewPng(pdf, workDir, page: page, dpi: dpi);

  @override
  Future<File> renderPwg({
    required File pdf,
    required List<int> order,
    required PrintOptions options,
    required Directory workDir,
    required void Function(String stage) onStage,
  }) async {
    final dpi = options.dpi;
    final width = (options.paper.widthPt / 72 * dpi).round();
    final height = (options.paper.heightPt / 72 * dpi).round();
    final grayscale = options.colorMode == ColorMode.monochrome;

    final pages = <PwgRawPage>[];
    for (var i = 0; i < order.length; i++) {
      onStage('Rendering page ${i + 1} of ${order.length}...');
      final out = File('${workDir.path}/page-${i + 1}.raw');
      pages.add(await _renderer.renderPageToRaw(
        pdf: pdf,
        page: order[i],
        output: out,
        width: width,
        height: height,
        dpi: dpi,
        grayscale: grayscale,
      ));
    }

    onStage('Encoding ${pages.length} page(s)...');
    final pwg = File('${workDir.path}/job.pwg');
    await PwgEncoder.encodeRawPages(
      pages: pages,
      dpi: dpi,
      pageWidthPt: options.paper.widthPt.round(),
      pageHeightPt: options.paper.heightPt.round(),
      grayscale: grayscale,
      output: pwg,
    );

    for (final page in pages) {
      try {
        await page.file.delete();
      } catch (_) {
        // Best effort: the work directory is removed anyway.
      }
    }

    return pwg;
  }
}
