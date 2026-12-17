import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myprinter/models/print_options.dart';
import 'package:myprinter/services/print_service.dart';
import 'package:myprinter/ui/home_page.dart';

class _FakePrintService extends PrintService {
  @override
  Future<PreviewOutcome> preview({
    required File input,
    required PrintOptions options,
  }) async {
    return const PreviewOutcome(pageCount: 10, pngBytes: null);
  }
}

Finder _rangeField() => find.byWidgetPredicate(
      (widget) =>
          widget is TextField && widget.decoration?.labelText == 'Page range',
    );

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('page_selection_test_');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  testWidgets('manual unticking switches dropdown to custom and updates range',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final file = File('${dir.path}/doc.pdf')
      ..writeAsStringSync('%PDF-1.4\n');

    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(
          initialFile: file,
          service: _FakePrintService(),
          bootstrapOnStart: false,
        ),
      ),
    );
    // Let the real file I/O in _openFile/_loadPreview finish.
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.text('10'), findsWidgets);

    // Range field is hidden for preset options.
    expect(_rangeField(), findsNothing);

    // Choose "Even pages only".
    final dropdown = find.text('All pages');
    await tester.ensureVisible(dropdown);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Even pages only').last);
    await tester.pumpAndSettle();

    expect(find.text('Even pages only'), findsOneWidget);
    expect(_rangeField(), findsNothing);

    // Un-tick page 2. Selected pages are now 4, 6, 8, 10.
    final pageTwo = find.text('2');
    await tester.ensureVisible(pageTwo);
    await tester.tap(pageTwo);
    await tester.pumpAndSettle();

    expect(find.text('Custom page range'), findsOneWidget);
    expect(_rangeField(), findsOneWidget);
    final field = tester.widget<TextField>(_rangeField());
    expect(field.controller?.text, '4, 6, 8, 10');
  });
}
