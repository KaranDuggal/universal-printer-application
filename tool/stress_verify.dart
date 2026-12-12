// ignore_for_file: avoid_print
// Stress-validates a large job over IPPS without printing.
//   fvm dart run tool/stress_verify.dart [path-to-pdf]
import 'dart:io';

import 'package:myprinter/models/print_options.dart';
import 'package:myprinter/services/gs_service.dart';
import 'package:myprinter/services/ipp_client.dart';

Future<void> main(List<String> args) async {
  final path = args.isNotEmpty ? args[0] : '/tmp/opencode/printtest/big.pdf';
  final file = File(path);
  if (!await file.exists()) {
    stderr.writeln('Missing input: $path');
    exit(2);
  }

  const options = PrintOptions(
    paper: PaperSize.a4,
    colorMode: ColorMode.monochrome,
    reverse: true,
    selection: PageSelection.even,
    dpi: 300,
  );

  final workDir = GhostscriptService.createWorkDir();
  try {
    final total = await GhostscriptService.pageCount(file);
    print('Input pages: $total');

    final renderWatch = Stopwatch()..start();
    final render = await GhostscriptService.render(
      inputPdf: file,
      options: options,
      workDir: workDir,
      onStage: (stage) => print('  · $stage'),
    );
    renderWatch.stop();
    final bytes = await render.pwgFile.length();
    print('Rendered ${render.pageCount} pages in ${renderWatch.elapsed}, '
        'PWG = ${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB');

    final ipp = IppClient(timeout: const Duration(seconds: 300));
    final uploadWatch = Stopwatch()..start();
    final response = await ipp.printJob(
      options: options,
      document: render.pwgFile,
      jobName: 'stress.pdf',
      validateOnly: true,
    );
    uploadWatch.stop();
    print('Upload took ${uploadWatch.elapsed}');
    print(response);
    print(response.isSuccess ? '✅ VALIDATE OK' : '❌ VALIDATE FAILED');
    if (!response.isSuccess) exit(1);
  } finally {
    await GhostscriptService.disposeWorkDir(workDir);
  }
}
