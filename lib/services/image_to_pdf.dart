import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../models/print_options.dart';

/// Converts a JPG/PNG photo into a single-page PDF laid out on the
/// selected paper with a small white margin, preserving aspect ratio.
class ImageToPdf {
  static Future<File> convert({
    required File input,
    required PaperSize paper,
    required Directory workDir,
    double marginPt = 18,
  }) async {
    final bytes = await input.readAsBytes();
    final decoded = img.decodeImage(bytes);
    if (decoded == null) {
      throw Exception('Unsupported image file');
    }

    // Apply EXIF orientation, then flatten transparency onto white.
    final oriented = img.bakeOrientation(decoded);
    final canvas = img.Image(
      width: oriented.width,
      height: oriented.height,
      numChannels: 3,
    );
    img.fill(canvas, color: img.ColorRgb8(255, 255, 255));
    img.compositeImage(canvas, oriented);

    final jpeg = img.encodeJpg(canvas, quality: 92);
    final pdf = _buildPdf(
      jpeg: jpeg,
      imageWidth: canvas.width,
      imageHeight: canvas.height,
      paper: paper,
      marginPt: marginPt,
    );

    final out = File(
      '${workDir.path}/photo-${DateTime.now().microsecondsSinceEpoch}.pdf',
    );
    await out.writeAsBytes(pdf, flush: true);
    return out;
  }

  static Uint8List _buildPdf({
    required Uint8List jpeg,
    required int imageWidth,
    required int imageHeight,
    required PaperSize paper,
    required double marginPt,
  }) {
    final pageW = paper.widthPt;
    final pageH = paper.heightPt;
    final availableW = (pageW - marginPt * 2).clamp(1, double.infinity);
    final availableH = (pageH - marginPt * 2).clamp(1, double.infinity);
    final scale = (availableW / imageWidth) < (availableH / imageHeight)
        ? availableW / imageWidth
        : availableH / imageHeight;
    final drawW = imageWidth * scale;
    final drawH = imageHeight * scale;
    final dx = (pageW - drawW) / 2;
    final dy = (pageH - drawH) / 2;

    final content = latin1.encode(
      'q\n${_f(drawW)} 0 0 ${_f(drawH)} ${_f(dx)} ${_f(dy)} cm\n/Im0 Do\nQ\n',
    );

    final chunks = <List<int>>[];
    var position = 0;

    void write(List<int> data) {
      chunks.add(data);
      position += data.length;
    }

    void writeStr(String text) => write(latin1.encode(text));

    final offsets = <int>[0];
    void writeObject(int number, void Function() body, {List<int>? tail}) {
      offsets.add(position);
      writeStr('$number 0 obj\n');
      body();
      if (tail != null) write(tail);
      writeStr('\nendobj\n');
    }

    writeStr('%PDF-1.4\n%\xE2\xE3\xCF\xD3\n');

    writeObject(1, () {
      writeStr('<< /Type /Catalog /Pages 2 0 R >>');
    });

    writeObject(2, () {
      writeStr('<< /Type /Pages /Kids [3 0 R] /Count 1 >>');
    });

    writeObject(3, () {
      writeStr(
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${_f(pageW)} ${_f(pageH)}] '
        '/Resources << /XObject << /Im0 4 0 R >> >> /Contents 5 0 R >>',
      );
    });

    writeObject(4, () {
      writeStr(
        '<< /Type /XObject /Subtype /Image /Width $imageWidth '
        '/Height $imageHeight /ColorSpace /DeviceRGB /BitsPerComponent 8 '
        '/Filter /DCTDecode /Length ${jpeg.length} >>\nstream\n',
      );
      write(jpeg);
      writeStr('\nendstream');
    });

    writeObject(5, () {
      writeStr('<< /Length ${content.length} >>\nstream\n');
      write(content);
      writeStr('\nendstream');
    });

    final xrefPosition = position;
    writeStr('xref\n0 6\n');
    writeStr('0000000000 65535 f \n');
    for (var i = 1; i <= 5; i++) {
      writeStr('${offsets[i].toString().padLeft(10, '0')} 00000 n \n');
    }
    writeStr('trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n$xrefPosition\n%%EOF\n');

    final builder = BytesBuilder(copy: false);
    for (final chunk in chunks) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  static String _f(double value) => value.toStringAsFixed(2);
}
