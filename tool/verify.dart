// ignore_for_file: avoid_print
// End-to-end verification of the printing pipeline WITHOUT using paper.
//
// 1. generates a 3-page PDF from images (photo path)
// 2. renders it to PWG raster in reverse + black & white (the two bug fixes)
// 3. sends it to the printer as an IPP Validate-Job (validates, does not print)
//
// Run:  fvm dart run tool/verify.dart
import 'dart:io';

import 'package:image/image.dart' as img;
import 'package:myprinter/models/print_options.dart';
import 'package:myprinter/services/gs_service.dart';
import 'package:myprinter/services/image_to_pdf.dart';
import 'package:myprinter/services/ipp_client.dart';

Future<void> main() async {
  final workDir = GhostscriptService.createWorkDir();
  try {
    final tools = await GhostscriptService.checkTools();
    print('Tools: ${tools.entries.map((e) => '${e.key}=${e.value}').join(', ')}');
    if (tools.values.any((v) => !v)) {
      stderr.writeln('Missing required tools.');
      exit(2);
    }

    final options = const PrintOptions(
      paper: PaperSize.a4,
      colorMode: ColorMode.monochrome,
      reverse: true,
      dpi: 150,
    );

    // Build three single-page image PDFs, then combine into a 3-page document.
    final parts = <String>[];
    for (var page = 1; page <= 3; page++) {
      final image = img.Image(width: 700, height: 900, numChannels: 3);
      img.fill(image, color: img.ColorRgb8(255, 255, 255));
      for (var i = 0; i < 5; i++) {
        img.fillRect(
          image,
          x1: 60,
          y1: 100 + i * 150,
          x2: 640,
          y2: 200 + i * 150,
          color: img.ColorRgb8(200 - i * 30, 40 + i * 30, 40 + i * 30),
        );
      }
      final pngFile = File('${workDir.path}/page-$page.png');
      await pngFile.writeAsBytes(img.encodePng(image));

      final pdf = await ImageToPdf.convert(
        input: pngFile,
        paper: options.paper,
        workDir: workDir,
      );
      parts.add(pdf.path);
    }
    final inputPdf = '${workDir.path}/input.pdf';
    final unite = await Process.run('pdfunite', [...parts, inputPdf]);
    if (unite.exitCode != 0) {
      stderr.writeln('pdfunite failed: ${unite.stderr}');
      exit(2);
    }
    print('Input PDF pages: ${await GhostscriptService.pageCount(File(inputPdf))}');

    final render = await GhostscriptService.render(
      inputPdf: File(inputPdf),
      options: options,
      workDir: workDir,
      onStage: (stage) => print('  · $stage'),
    );
    print('PWG size: ${await render.pwgFile.length()} bytes');
    print('Page order sent: ${render.order.join(' → ')}');

    final ipp = IppClient();

    print('');
    print('--- printer probe (Get-Printer-Attributes) ---');
    final probe = await ipp.getPrinterAttributes(options);
    print(probe);

    print('');
    print('--- job validation (no paper used) ---');
    final response = await ipp.printJob(
      options: options,
      document: render.pwgFile,
      jobName: 'verify.pdf',
      validateOnly: true,
    );
    print('');
    print(response);
    print(response.isSuccess ? '\n✅ VALIDATE OK — pipeline works.' : '\n❌ VALIDATE FAILED.');
    if (!response.isSuccess) exit(1);
  } finally {
    await GhostscriptService.disposeWorkDir(workDir);
  }
}
