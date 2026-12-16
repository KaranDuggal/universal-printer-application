import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:myprinter/models/print_options.dart';
import 'package:myprinter/services/image_to_pdf.dart';
import 'package:myprinter/services/pwg_encoder.dart';

/// Encodes the same page through [PwgEncoder.encodeRawPages] in colour and
/// grayscale so `pwgtopdf` can verify the files offline.
Future<void> main() async {
  final dir = Directory.systemTemp.createTempSync('raw_pwg_verify_');

  final source = img.Image(width: 400, height: 560);
  img.fill(source, color: img.ColorRgb8(255, 255, 255));
  img.fillRect(
    source,
    x1: 40,
    y1: 40,
    x2: 160,
    y2: 160,
    color: img.ColorRgb8(220, 30, 30),
  );
  img.fillRect(
    source,
    x1: 180,
    y1: 40,
    x2: 300,
    y2: 160,
    color: img.ColorRgb8(30, 170, 60),
  );
  img.fillRect(
    source,
    x1: 40,
    y1: 200,
    x2: 160,
    y2: 320,
    color: img.ColorRgb8(30, 60, 210),
  );

  final png = File('${dir.path}/src.png')
    ..writeAsBytesSync(img.encodePng(source));
  final pdf = await ImageToPdf.convert(
    input: png,
    paper: PaperSize.a6,
    workDir: dir,
  );

  final gs = await Process.run('gs', [
    '-q',
    '-dNOPAUSE',
    '-dBATCH',
    '-dSAFER',
    '-sDEVICE=ppmraw',
    '-r100',
    '-dDEVICEWIDTHPOINTS=298',
    '-dDEVICEHEIGHTPOINTS=420',
    '-dFIXEDMEDIA',
    '-dPDFFitPage',
    '-o',
    '${dir.path}/page-%d.ppm',
    pdf.path,
  ]);
  if (gs.exitCode != 0) {
    stderr.writeln(gs.stderr);
    exit(1);
  }

  final ppm = await PpmImage.read(File('${dir.path}/page-1.ppm'));
  final rgb = File('${dir.path}/page.rgb')
    ..writeAsBytesSync(ppm.pixels);

  final gray = Uint8List(ppm.width * ppm.height);
  for (var i = 0; i < gray.length; i++) {
    final r = ppm.pixels[i * 3];
    final g = ppm.pixels[i * 3 + 1];
    final b = ppm.pixels[i * 3 + 2];
    gray[i] = (r * 299 + g * 587 + b * 114) ~/ 1000;
  }
  final grayFile = File('${dir.path}/page.gray')..writeAsBytesSync(gray);

  await PwgEncoder.encodeRawPages(
    pages: [PwgRawPage(file: rgb, width: ppm.width, height: ppm.height)],
    dpi: 100,
    pageWidthPt: 298,
    pageHeightPt: 420,
    grayscale: false,
    output: File('${dir.path}/color.pwg'),
  );
  await PwgEncoder.encodeRawPages(
    pages: [
      PwgRawPage(file: grayFile, width: ppm.width, height: ppm.height),
    ],
    dpi: 100,
    pageWidthPt: 298,
    pageHeightPt: 420,
    grayscale: true,
    output: File('${dir.path}/gray.pwg'),
  );

  stdout.writeln(dir.path);
}
