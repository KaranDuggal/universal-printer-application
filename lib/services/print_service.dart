import 'dart:io';
import 'dart:typed_data';

import '../models/print_options.dart';
import 'gs_service.dart';
import 'image_to_pdf.dart';
import 'ipp_client.dart';
import 'render_service.dart';

class PrinterInfo {
  const PrinterInfo({
    required this.makeAndModel,
    required this.state,
    required this.reasons,
    this.supportsDuplex,
  });

  final String makeAndModel;
  final String state;
  final String reasons;

  /// Whether the printer can print both sides automatically.
  ///
  /// `null` means the printer did not report anything we could use.
  final bool? supportsDuplex;
}

/// Reads IPP duplex capabilities.
///
/// Standard attribute is `sides-supported` (`one-sided`,
/// `two-sided-long-edge`, `two-sided-short-edge`); older printers use the
/// boolean `duplex-supported`. Some Epson EcoTank models omit both over IPP,
/// so a small model fallback keeps the manual-duplex hint working for them.
bool? inferDuplexSupport(IppResponse response, {required String makeAndModel}) {
  final sides = response.texts('sides-supported');
  if (sides.isNotEmpty) {
    return sides.any((side) => side.startsWith('two-sided'));
  }

  final duplexSupported = response.boolean('duplex-supported');
  if (duplexSupported != null) return duplexSupported;

  final model = makeAndModel.toLowerCase();
  if (RegExp(r'\bl325[0-5]\b').hasMatch(model)) return false;
  return null;
}

class PreviewOutcome {
  const PreviewOutcome({
    required this.pageCount,
    required this.pngBytes,
  });

  final int pageCount;
  final Uint8List? pngBytes;
}

class PrintOutcome {
  const PrintOutcome({
    required this.response,
    required this.pageCount,
    required this.order,
  });

  final IppResponse response;
  final int pageCount;
  final List<int> order;
}

/// High-level printing workflow. Everything happens on this device and talks
/// straight to the printer over IPP — there is no server or cloud relay.
class PrintService {
  PrintService({IppClient? ipp, RenderService? renderer})
      : _ipp = ipp ?? IppClient(timeout: const Duration(seconds: 300)),
        _renderer = renderer ?? RenderService.instance;

  final IppClient _ipp;
  final RenderService _renderer;

  Future<PrinterInfo> probe(PrintOptions options) async {
    // Probes should fail fast; big jobs get the long timeout above.
    final response = await IppClient(timeout: const Duration(seconds: 20))
        .getPrinterAttributes(options);
    if (!response.isSuccess) {
      throw Exception('Printer error: ${response.statusMessage}');
    }
    final makeAndModel =
        response.text('printer-make-and-model') ?? 'Unknown printer';
    return PrinterInfo(
      makeAndModel: makeAndModel,
      state: printerStateText(response.integer('printer-state') ?? 0),
      reasons: response.text('printer-state-reasons') ?? 'none',
      supportsDuplex: inferDuplexSupport(
        response,
        makeAndModel: makeAndModel,
      ),
    );
  }

  Future<PreviewOutcome> preview({
    required File input,
    required PrintOptions options,
  }) async {
    final workDir = GhostscriptService.createWorkDir();
    try {
      final pdf = await _asPdf(input, options, workDir);
      final count = await _renderer.pageCount(pdf);
      final png = await _renderer.previewPng(pdf, workDir);
      final bytes = png == null ? null : await png.readAsBytes();
      return PreviewOutcome(pageCount: count, pngBytes: bytes);
    } finally {
      await GhostscriptService.disposeWorkDir(workDir);
    }
  }

  Future<PrintOutcome> print({
    required File input,
    required PrintOptions options,
    Set<int>? pages,
    required void Function(String stage) onStage,
  }) async {
    final workDir = GhostscriptService.createWorkDir();
    try {
      onStage('Preparing document...');
      final pdf = await _asPdf(input, options, workDir);

      final render = await _renderer.render(
        inputPdf: pdf,
        options: options,
        workDir: workDir,
        onStage: onStage,
        selectedPages: pages,
      );

      onStage('Checking printer...');
      // Wake a sleeping printer and fail fast *before* the slow upload. If the
      // printer is unreachable, the user learns that in seconds instead of
      // waiting out a multi-minute transfer.
      await probe(options);

      onStage(
        'Sending ${render.pageCount} page(s) to ${options.printerHost}...',
      );
      final response = await _ipp.printJob(
        options: options,
        document: render.pwgFile,
        jobName: input.uri.pathSegments.isEmpty
            ? 'Universal Printer Application job'
            : input.uri.pathSegments.last,
      );

      if (!response.isSuccess) {
        throw Exception('Printer rejected the job: ${response.statusMessage}');
      }

      return PrintOutcome(
        response: response,
        pageCount: render.pageCount,
        order: render.order,
      );
    } finally {
      await GhostscriptService.disposeWorkDir(workDir);
    }
  }

  Future<File> _asPdf(
    File input,
    PrintOptions options,
    Directory workDir,
  ) async {
    if (await _looksLikePdf(input)) {
      return input;
    }
    return ImageToPdf.convert(
      input: input,
      paper: options.paper,
      workDir: workDir,
    );
  }

  /// Checks the `%PDF` magic bytes rather than the file name.
  ///
  /// Android's document picker hands over a cached copy, and the extension is
  /// not always preserved.
  static Future<bool> _looksLikePdf(File input) async {
    try {
      final raf = await input.open();
      try {
        final head = await raf.read(1024);
        for (var i = 0; i + 3 < head.length; i++) {
          if (head[i] == 0x25 &&
              head[i + 1] == 0x50 &&
              head[i + 2] == 0x44 &&
              head[i + 3] == 0x46) {
            return true;
          }
        }
        return false;
      } finally {
        await raf.close();
      }
    } catch (_) {
      return false;
    }
  }
}
