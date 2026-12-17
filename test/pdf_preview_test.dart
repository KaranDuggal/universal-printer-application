import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myprinter/models/print_options.dart';
import 'package:myprinter/services/print_service.dart';
import 'package:myprinter/ui/home_page.dart';

class _FakePreviewService extends PrintService {
  final List<int> requestedPreviewPages = <int>[];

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
    requestedPreviewPages.add(page);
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
    dir = Directory.systemTemp.createTempSync('pdf_preview_test_');
    file = File('${dir.path}/sample.pdf')
      ..writeAsStringSync('%PDF-1.4\n');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  testWidgets('PDF preview tab scrolls vertically through the document',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final service = _FakePreviewService();
    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(
          initialFile: file,
          service: service,
          bootstrapOnStart: false,
        ),
      ),
    );
    await _settleIo(tester);

    // Printing controls are the default tab.
    expect(find.text('All pages'), findsOneWidget);

    await tester.tap(find.text('PDF preview'));
    await tester.pumpAndSettle();

    expect(find.text('sample.pdf'), findsOneWidget);
    expect(find.text('Page 1'), findsOneWidget);
    expect(find.text('Selected for printing'), findsWidgets);
    expect(find.text('100%'), findsOneWidget);

    // Zoom in, zoom out and reset.
    await tester.tap(find.byTooltip('Zoom in'));
    await tester.pumpAndSettle();
    expect(find.text('125%'), findsOneWidget);
    await tester.tap(find.byTooltip('Zoom in'));
    await tester.pumpAndSettle();
    expect(find.text('150%'), findsOneWidget);
    await tester.tap(find.byTooltip('Zoom out'));
    await tester.pumpAndSettle();
    expect(find.text('125%'), findsOneWidget);
    await tester.tap(find.byTooltip('Reset zoom'));
    await tester.pumpAndSettle();
    expect(find.text('100%'), findsOneWidget);
    await tester.tap(find.byTooltip('Zoom out'));
    await tester.pumpAndSettle();
    expect(find.text('75%'), findsOneWidget);

    final list = find.byType(ListView);
    expect(list, findsOneWidget);
    expect(tester.widget<ListView>(list).scrollDirection, Axis.vertical);
    expect(find.text('5 page(s) · scroll vertically'), findsOneWidget);

    // Scroll down until the last page is built and visible.
    await tester.scrollUntilVisible(
      find.text('Page 5'),
      250,
      scrollable: find.descendant(
        of: list,
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Page 5'), findsOneWidget);
    expect(service.requestedPreviewPages, containsAll(<int>[1, 5]));
  });

  testWidgets('preview tab offers a way back to print settings',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 2200);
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

    // Untick every page, then confirm unselected pages are clearly marked.
    final clearButton = find.text('Clear');
    await tester.ensureVisible(clearButton);
    await tester.tap(clearButton);
    await tester.pumpAndSettle();

    await tester.tap(find.text('PDF preview'));
    await tester.pumpAndSettle();
    expect(find.text('Page 1'), findsOneWidget);
    expect(find.text('Not selected for printing'), findsWidgets);

    await tester.tap(find.text('Print settings'));
    await tester.pumpAndSettle();

    // Back on the print tab (clearing ticks switched the filter to custom).
    expect(find.text('Custom page range'), findsOneWidget);
    expect(find.text('Print order'), findsOneWidget);
  });

  testWidgets('preview tab shows an empty state before a file is chosen',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 2200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(
          service: _FakePreviewService(),
          bootstrapOnStart: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('PDF preview'));
    await tester.pumpAndSettle();

    expect(find.text('Choose a document to preview'), findsOneWidget);
    expect(find.text('Browse files'), findsOneWidget);
  });
}
