import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:myprinter/services/launch_file.dart';

void main() {
  late Directory dir;
  late File pdf;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('launch_file_test_');
    pdf = File('${dir.path}${Platform.pathSeparator}sample.pdf')
      ..writeAsStringSync('%PDF-1.4');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('finds a file passed as a plain path', () {
    expect(launchFileFromArguments([pdf.path])?.path, pdf.path);
  });

  test('finds a file passed as a file:// URI', () {
    expect(launchFileFromArguments([pdf.uri.toString()])?.path, pdf.path);
  });

  test('ignores switches and missing paths', () {
    final missing = '${dir.path}${Platform.pathSeparator}missing.pdf';
    expect(
      launchFileFromArguments(['--verbose', missing, pdf.path])?.path,
      pdf.path,
    );
    expect(launchFileFromArguments(['--verbose']), isNull);
    expect(launchFileFromArguments(const []), isNull);
  });

  test('ignores directories', () {
    expect(launchFileFromArguments([dir.path]), isNull);
  });
}
