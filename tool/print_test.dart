// ignore_for_file: avoid_print
// Sends a real one-page test print straight to the printer over IPPS.
//
//   fvm dart run tool/print_test.dart
//
// This uses one sheet of paper. It exercises the exact same path as the app:
// PDF -> PWG raster -> direct IPP Print-Job.
import 'dart:io';

import 'package:myprinter/models/print_options.dart';
import 'package:myprinter/services/gs_service.dart';
import 'package:myprinter/services/ipp_client.dart';

Future<void> main() async {
  final workDir = GhostscriptService.createWorkDir();
  try {
    final psFile = File('${workDir.path}/test.ps');
    await psFile.writeAsString(r'''%!PS-Adobe-3.0
/Helvetica-Bold findfont 42 scalefont setfont
72 710 moveto (MyPrinter) show
/Helvetica findfont 20 scalefont setfont
72 680 moveto (Direct IPP test page) show
/Helvetica findfont 16 scalefont setfont
72 650 moveto (If you can read this, printing works.) show
72 628 moveto (Sent by the MyPrinter app - no server involved.) show
0.15 setgray
newpath 60 60 moveto 552 60 lineto 552 760 lineto 60 760 lineto closepath stroke
showpage
''');

    final pdfFile = File('${workDir.path}/test.pdf');
    final conv = await Process.run('gs', [
      '-q',
      '-dNOPAUSE',
      '-dBATCH',
      '-dSAFER',
      '-sDEVICE=pdfwrite',
      '-o',
      pdfFile.path,
      psFile.path,
    ]);
    if (conv.exitCode != 0) {
      stderr.writeln('Could not build test PDF: ${conv.stderr}');
      exit(2);
    }

    const options = PrintOptions(
      paper: PaperSize.a4,
      colorMode: ColorMode.color,
      dpi: 300,
      quality: PrintQuality.normal,
    );

    final render = await GhostscriptService.render(
      inputPdf: pdfFile,
      options: options,
      workDir: workDir,
      onStage: (stage) => print('  · $stage'),
    );

    print('Sending to ${options.printerUri} ...');
    final response = await IppClient().printJob(
      options: options,
      document: render.pwgFile,
      jobName: 'MyPrinter test page',
    );
    print('');
    print(response);
    print(response.isSuccess
        ? '\n✅ Test page sent. Check the printer.'
        : '\n❌ Print failed.');
    if (!response.isSuccess) exit(1);
  } finally {
    await GhostscriptService.disposeWorkDir(workDir);
  }
}
