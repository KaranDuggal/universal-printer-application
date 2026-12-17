import 'dart:io';
import 'dart:typed_data';

import '../models/print_options.dart';
import 'gs_service.dart';
import 'image_to_pdf.dart';
import 'ipp_client.dart';
import 'pwg_batcher.dart';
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
    required this.responses,
    required this.pageCount,
    required this.order,
  });

  /// One response per sequential IPP job (large jobs are split into batches).
  final List<IppResponse> responses;
  final int pageCount;
  final List<int> order;

  IppResponse get response => responses.last;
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
      final png = await _renderer.previewPng(
        pdf,
        workDir,
        pageNumbers: options.pageNumbers,
      );
      final bytes = png == null ? null : await png.readAsBytes();
      return PreviewOutcome(pageCount: count, pngBytes: bytes);
    } finally {
      await GhostscriptService.disposeWorkDir(workDir);
    }
  }

  /// Renders a single preview page for the PDF preview tab. Page 1 is also
  /// produced by [preview]; this covers the pages reached with next/previous.
  Future<Uint8List?> previewPage({
    required File input,
    required PrintOptions options,
    required int page,
  }) async {
    final workDir = GhostscriptService.createWorkDir();
    try {
      final pdf = await _asPdf(input, options, workDir);
      final png = await _renderer.previewPng(
        pdf,
        workDir,
        page: page,
        pageNumbers: options.pageNumbers,
      );
      return png == null ? null : await png.readAsBytes();
    } finally {
      await GhostscriptService.disposeWorkDir(workDir);
    }
  }

  Future<PrintOutcome> print({
    required File input,
    required PrintOptions options,
    Set<int>? pages,
    required void Function(String stage) onStage,
    /// Called once after every batch the printer accepts, with the number of
    /// pages sent so far and the original page numbers still to send (in
    /// print order). Used to persist resumable print history.
    Future<void> Function(int sentPages, List<int> remainingPages)?
        onProgress,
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

      // Large single uploads can be aborted by the printer near completion.
      // Split them into small sequential IPP jobs with their own sync word.
      List<PwgBatch> batches;
      try {
        batches = await PwgBatcher.split(
          source: render.pwgFile,
          workDir: workDir,
        );
      } catch (_) {
        // If the raster stream cannot be parsed, fall back to one job rather
        // than failing the print outright.
        batches = [
          PwgBatch(
            file: render.pwgFile,
            startPageIndex: 0,
            pageCount: render.pageCount,
            sizeBytes: await render.pwgFile.length(),
          ),
        ];
      }

      final baseJobName = input.uri.pathSegments.isEmpty
          ? 'Universal Printer Application job'
          : input.uri.pathSegments.last;
      final responses = <IppResponse>[];
      var sentPages = 0;

      for (var i = 0; i < batches.length; i++) {
        final batch = batches[i];
        final firstPage = batch.startPageIndex + 1;
        final lastPage = batch.startPageIndex + batch.pageCount;
        final partLabel = batches.length == 1
            ? ''
            : ' (part ${i + 1}/${batches.length}, pages $firstPage-$lastPage)';

        // If the printer ran out of paper (or the cover is open, etc.) while
        // earlier batches were printing, pause here instead of piling more
        // jobs into its queue and eventually failing with server-error-busy.
        if (i > 0) {
          await _waitIfPrinterNeedsAttention(
            options: options,
            onStage: onStage,
            partIndex: i,
            partCount: batches.length,
          );
        }

        onStage(
          batches.length == 1
              ? 'Sending ${render.pageCount} page(s) to ${options.printerHost}...'
              : 'Sending part ${i + 1} of ${batches.length} '
                    '(${batch.pageCount} page(s)) to ${options.printerHost}...',
        );

        IppResponse response;
        try {
          response = await _printBatchWithBusyRetry(
            options: options,
            batch: batch,
            jobName: '$baseJobName$partLabel',
            onStage: onStage,
            partIndex: i,
            partCount: batches.length,
          );
        } catch (e) {
          if (batches.length == 1) rethrow;
          final detail = e.toString().replaceFirst('Exception: ', '');
          if (sentPages == 0) {
            throw Exception(
              'Part ${i + 1} of ${batches.length} '
              '(${batch.pageCount} page(s)) failed: $detail',
            );
          }
          throw Exception(
            'Part ${i + 1} of ${batches.length} (pages $firstPage-$lastPage) '
            'failed after $sentPages page(s) were already sent in earlier '
            'job(s): $detail',
          );
        }

        responses.add(response);
        sentPages += batch.pageCount;
        if (i < batches.length - 1) {
          await onProgress?.call(
            sentPages,
            render.order.sublist(sentPages),
          );
        }
      }

      return PrintOutcome(
        responses: responses,
        pageCount: render.pageCount,
        order: render.order,
      );
    } finally {
      await GhostscriptService.disposeWorkDir(workDir);
    }
  }

  /// How long to keep waiting for paper/cover/busy problems to be fixed.
  /// The user can always close the app to stop waiting.
  static const Duration _printerWaitLimit = Duration(minutes: 30);

  /// Sends one batch, waiting and retrying when the printer is still busy,
  /// out of paper, or otherwise needs attention.
  Future<IppResponse> _printBatchWithBusyRetry({
    required PrintOptions options,
    required PwgBatch batch,
    required String jobName,
    required void Function(String stage) onStage,
    required int partIndex,
    required int partCount,
  }) async {
    final deadline = DateTime.now().add(_printerWaitLimit);
    var retryDelay = 2;
    while (true) {
      final response = await _ipp.printJob(
        options: options,
        document: batch.file,
        jobName: jobName,
      );
      if (response.isSuccess) return response;

      final retryable = response.statusCode == 0x0504 || // device error
          response.statusCode == 0x0505 || // temporary error
          response.statusCode == 0x0506 || // not accepting jobs
          response.statusCode == 0x0507; // busy
      if (!retryable) {
        if (partCount == 1) {
          throw Exception(
            'Printer rejected the job: ${response.statusMessage}',
          );
        }
        throw Exception(
          'Printer rejected part ${partIndex + 1} of $partCount: '
          '${response.statusMessage}',
        );
      }

      // Wait for paper to be added, a jam/cover to be cleared, or the
      // previous batch to finish, then resend this batch.
      await _waitForPrinterReady(
        options: options,
        onStage: onStage,
        partIndex: partIndex,
        partCount: partCount,
        deadline: deadline,
      );
      await Future<void>.delayed(Duration(seconds: retryDelay));
      retryDelay = (retryDelay * 2).clamp(2, 30).toInt();
    }
  }

  /// Probes once and waits only if the printer is currently blocked.
  Future<void> _waitIfPrinterNeedsAttention({
    required PrintOptions options,
    required void Function(String stage) onStage,
    required int partIndex,
    required int partCount,
  }) async {
    PrinterInfo info;
    try {
      info = await probe(options);
    } catch (_) {
      // Let the upload attempt report a real connection error.
      return;
    }
    if (!_needsAttention(info)) return;
    await _waitForPrinterReady(
      options: options,
      onStage: onStage,
      partIndex: partIndex,
      partCount: partCount,
      deadline: DateTime.now().add(_printerWaitLimit),
    );
  }

  /// Polls the printer until it is idle and not reporting a blocking reason.
  Future<void> _waitForPrinterReady({
    required PrintOptions options,
    required void Function(String stage) onStage,
    required int partIndex,
    required int partCount,
    required DateTime deadline,
  }) async {
    var lastMessage = '';
    while (DateTime.now().isBefore(deadline)) {
      PrinterInfo? info;
      try {
        info = await probe(options);
      } catch (_) {
        // Printer asleep/unreachable: keep waiting while the user fixes it.
      }

      if (info != null && !_needsAttention(info) && info.state != 'processing') {
        return;
      }

      final String message;
      if (info == null) {
        message = 'Printer unreachable — waiting for it to come back...';
      } else if (info.state == 'processing') {
        message = 'Waiting for the printer to finish the current pages...';
      } else {
        final reason = _blockingReason(info.reasons) ??
            'the printer is stopped (${info.reasons})';
        message = 'Printer needs attention ($reason) — '
            'add paper or clear the error to continue...';
      }
      final full = partCount > 1
          ? '$message (part ${partIndex + 1} of $partCount)'
          : message;
      if (full != lastMessage) {
        onStage(full);
        lastMessage = full;
      }
      await Future<void>.delayed(const Duration(seconds: 5));
    }
    throw Exception(
      'Printer did not become ready within ${_printerWaitLimit.inMinutes} '
      'minutes. Fix the printer, then print again.',
    );
  }

  static bool _needsAttention(PrinterInfo info) =>
      info.state == 'stopped' || _blockingReason(info.reasons) != null;

  /// Maps IPP `printer-state-reasons` to a short human-readable cause.
  static String? _blockingReason(String reasons) {
    final text = reasons.toLowerCase();
    if (text.isEmpty || text == 'none') return null;
    if (text.contains('media-empty') || text.contains('media-needed')) {
      return 'out of paper';
    }
    if (text.contains('media-jam')) return 'paper jam';
    if (text.contains('cover-open') || text.contains('door-open')) {
      return 'cover open';
    }
    if (text.contains('input-tray-missing')) return 'paper tray missing';
    if (text.contains('output-area-full')) return 'output tray full';
    return null;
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
