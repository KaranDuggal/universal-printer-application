import 'dart:io';
import 'dart:typed_data';

import '../models/print_options.dart';
import 'gs_service.dart';
import 'image_to_pdf.dart';
import 'ipp_client.dart';

class PrinterInfo {
  const PrinterInfo({
    required this.makeAndModel,
    required this.state,
    required this.reasons,
  });

  final String makeAndModel;
  final String state;
  final String reasons;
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
  PrintService({IppClient? ipp})
      : _ipp = ipp ?? IppClient(timeout: const Duration(seconds: 300));

  final IppClient _ipp;

  Future<PrinterInfo> probe(PrintOptions options) async {
    // Probes should fail fast; big jobs get the long timeout above.
    final response = await IppClient(timeout: const Duration(seconds: 20))
        .getPrinterAttributes(options);
    if (!response.isSuccess) {
      throw Exception('Printer error: ${response.statusMessage}');
    }
    return PrinterInfo(
      makeAndModel: response.text('printer-make-and-model') ?? 'Unknown printer',
      state: printerStateText(response.integer('printer-state') ?? 0),
      reasons: response.text('printer-state-reasons') ?? 'none',
    );
  }

  Future<PreviewOutcome> preview({
    required File input,
    required PrintOptions options,
  }) async {
    final workDir = GhostscriptService.createWorkDir();
    try {
      final pdf = await _asPdf(input, options, workDir);
      final count = await GhostscriptService.pageCount(pdf);
      final png = await GhostscriptService.preview(pdf, workDir);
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

      final render = await GhostscriptService.render(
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
    if (input.path.toLowerCase().endsWith('.pdf')) {
      return input;
    }
    return ImageToPdf.convert(
      input: input,
      paper: options.paper,
      workDir: workDir,
    );
  }
}
