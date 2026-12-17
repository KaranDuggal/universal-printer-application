import 'dart:io';

import 'package:flutter/services.dart';

import 'pwg_encoder.dart';

/// Renders PDF pages using Android's built-in `PdfRenderer`.
///
/// Android has no Ghostscript or poppler, but `android.graphics.pdf.PdfRenderer`
/// is part of the platform. The native side writes raw pixels to a file so a
/// whole page never has to cross the method channel.
class AndroidPdfRenderer {
  static const MethodChannel _channel =
      MethodChannel('com.duggal.myprinter/pdf');

  Future<int> pageCount(File pdf) async {
    final count = await _channel.invokeMethod<int>('pageCount', {
      'path': pdf.path,
    });
    if (count == null || count <= 0) {
      throw Exception('Could not read PDF: ${pdf.path}');
    }
    return count;
  }

  Future<File?> previewPng(
    File pdf,
    Directory workDir, {
    required int page,
    required int dpi,
    bool pageNumbers = false,
  }) async {
    final out = File('${workDir.path}/preview.png');
    final ok = await _channel.invokeMethod<bool>('preview', {
      'path': pdf.path,
      'page': page,
      'dpi': dpi,
      'outPath': out.path,
      if (pageNumbers) 'label': 'Page $page',
    });
    if (ok != true) return null;
    return await out.exists() ? out : null;
  }

  /// Renders one page straight into [output] as a complete PWG Raster page
  /// (the supplied 1796-byte header followed by native RLE-encoded rows).
  ///
  /// Doing the RLE loop in Kotlin makes encoding a 73-page job take seconds
  /// instead of many minutes in Dart.
  Future<void> renderPageToPwg({
    required File pdf,
    required int page,
    required File output,
    required int width,
    required int height,
    required int dpi,
    required bool grayscale,
    required Uint8List header,
    String? label,
  }) async {
    final result = await _channel
        .invokeMethod<Map<Object?, Object?>>('renderPagePwg', {
      'path': pdf.path,
      'page': page,
      'width': width,
      'height': height,
      'dpi': dpi,
      'grayscale': grayscale,
      'header': header,
      'label': ?label,
      'outPath': output.path,
    });
    if (result == null) {
      throw Exception('Rendering page $page failed');
    }
  }

  /// Renders one page into [output] as raw RGB or grayscale pixels.
  ///
  /// The page is scaled to fit [width] x [height] pixels while keeping its
  /// aspect ratio, and centred on white — the same layout Ghostscript gets
  /// from `-dPDFFitPage -dFIXEDMEDIA` on the desktop.
  Future<PwgRawPage> renderPageToRaw({
    required File pdf,
    required int page,
    required File output,
    required int width,
    required int height,
    required int dpi,
    required bool grayscale,
    String? label,
  }) async {
    final result = await _channel
        .invokeMethod<Map<Object?, Object?>>('renderPage', {
      'path': pdf.path,
      'page': page,
      'width': width,
      'height': height,
      'dpi': dpi,
      'grayscale': grayscale,
      'label': ?label,
      'outPath': output.path,
    });
    if (result == null) {
      throw Exception('Rendering page $page failed');
    }
    final actualWidth = (result['width'] as num?)?.toInt() ?? width;
    final actualHeight = (result['height'] as num?)?.toInt() ?? height;
    return PwgRawPage(
      file: output,
      width: actualWidth,
      height: actualHeight,
    );
  }
}
