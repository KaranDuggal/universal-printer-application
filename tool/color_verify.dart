// ignore_for_file: avoid_print
// Renders a colour PDF through the real app pipeline and validates the PWG
// structure (no paper). Run:
//   fvm dart run tool/color_verify.dart [file.pdf]
import 'dart:io';

import 'package:myprinter/models/print_options.dart';
import 'package:myprinter/services/gs_service.dart';
import 'package:myprinter/services/ipp_client.dart';

Future<void> main(List<String> args) async {
  final input = File(
    args.isNotEmpty
        ? args.first
        : '/home/duggal/Pictures/print-color-test-page-basic-1.pdf',
  );
  final dpi = args.length > 1 ? int.parse(args[1]) : 300;
  final options = PrintOptions(
    colorMode: ColorMode.color,
    dpi: dpi,
  );

  final workDir = GhostscriptService.createWorkDir();
  try {
    final render = await GhostscriptService.render(
      inputPdf: input,
      options: options,
      workDir: workDir,
      onStage: (stage) => print('  · $stage'),
    );

    final bytes = await render.pwgFile.readAsBytes();
    int be32(int offset) {
      final at = 4 + offset;
      return (bytes[at] << 24) |
          (bytes[at + 1] << 16) |
          (bytes[at + 2] << 8) |
          bytes[at + 3];
    }

    print('');
    print('PWG: ${(bytes.length / (1024 * 1024)).toStringAsFixed(2)} MB');
    print('MediaClass: ${String.fromCharCodes(bytes.sublist(4, 13))}');
    print('Width x height: ${be32(372)} x ${be32(376)} px');
    print('Bits/color: ${be32(384)}  bits/pixel: ${be32(388)}  '
        'bytes/line: ${be32(392)}');
    print('Colour space: ${be32(400)} (19 = sRGB)  '
        'order: ${be32(396)} (0 = chunky)');
    print('Pages in job: ${render.pageCount}');

    // Keep a copy for external checks (pwgtopdf → PDF → image).
    final copy = File('/tmp/opencode/colortest/encoded.pwg');
    await copy.parent.create(recursive: true);
    await copy.writeAsBytes(bytes);
    print('Copy: ${copy.path}');

    final response = await IppClient(timeout: const Duration(seconds: 300))
        .printJob(
      options: options,
      document: render.pwgFile,
      jobName: 'colour verify',
      validateOnly: true,
    );
    print('');
    print(response);
    print(response.isSuccess ? '✅ VALIDATE OK' : '❌ VALIDATE FAILED');
    if (!response.isSuccess) exit(1);
  } finally {
    await GhostscriptService.disposeWorkDir(workDir);
  }
}
