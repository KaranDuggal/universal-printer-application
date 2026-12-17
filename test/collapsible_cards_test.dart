import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myprinter/models/print_options.dart';
import 'package:myprinter/services/print_service.dart';
import 'package:myprinter/ui/home_page.dart';

class _FakePreviewService extends PrintService {
  @override
  Future<PreviewOutcome> preview({
    required File input,
    required PrintOptions options,
  }) async {
    return const PreviewOutcome(pageCount: 5, pngBytes: null);
  }

  @override
  Future<Uint8List?> previewPage({
    required File input,
    required PrintOptions options,
    required int page,
  }) async {
    return null;
  }
}

Future<void> _settleIo(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

void main() {
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('collapsible_cards_test_');
    file = File('${dir.path}/sample.pdf')..writeAsStringSync('%PDF-1.4\n');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  testWidgets('pages, print order and printer cards collapse and expand',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(
          initialFile: file,
          service: _FakePreviewService(),
          bootstrapOnStart: false,
        ),
      ),
    );
    await _settleIo(tester);

    // All three sections start expanded.
    expect(find.text('Select all'), findsOneWidget);
    expect(find.text('Printer IP address'), findsOneWidget);
    expect(find.byTooltip('Collapse Pages to print'), findsOneWidget);
    expect(find.byTooltip('Collapse Print order'), findsOneWidget);
    expect(find.byTooltip('Collapse Printer'), findsOneWidget);

    // Pages to print collapses.
    await tester.tap(find.text('Pages to print'));
    await tester.pumpAndSettle();
    expect(find.text('Select all'), findsNothing);
    expect(find.byTooltip('Expand Pages to print'), findsOneWidget);

    // Print order collapses.
    await tester.tap(find.text('Print order'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Expand Print order'), findsOneWidget);

    // Printer collapses.
    await tester.tap(find.text('Printer').first);
    await tester.pumpAndSettle();
    expect(find.text('Printer IP address'), findsNothing);
    expect(find.byTooltip('Expand Printer'), findsOneWidget);

    // Expanding again restores the content.
    await tester.tap(find.text('Pages to print'));
    await tester.pumpAndSettle();
    expect(find.text('Select all'), findsOneWidget);

    await tester.tap(find.text('Printer').first);
    await tester.pumpAndSettle();
    expect(find.text('Printer IP address'), findsOneWidget);
  });

  testWidgets('phone layout orders cards document, settings, pages, order, printer',
      (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(
          initialFile: file,
          service: _FakePreviewService(),
          bootstrapOnStart: false,
        ),
      ),
    );
    await _settleIo(tester);

    double topOf(String label) => tester.getTopLeft(find.text(label)).dy;
    final document = topOf('Document');
    final settings = topOf('Settings');
    final pages = topOf('Pages to print');
    final order = topOf('Print order');
    final printer = topOf('Printer');

    expect(document, lessThan(settings));
    expect(settings, lessThan(pages));
    expect(pages, lessThan(order));
    expect(order, lessThan(printer));
  });
}
