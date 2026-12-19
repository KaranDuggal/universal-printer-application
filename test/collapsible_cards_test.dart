import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myprinter/models/print_options.dart';
import 'package:myprinter/services/print_service.dart';
import 'package:myprinter/ui/home_page.dart';

class _FakePreviewService extends PrintService {
  _FakePreviewService({this.pageCount = 5});

  final int pageCount;

  @override
  Future<PreviewOutcome> preview({
    required File input,
    required PrintOptions options,
  }) async {
    return PreviewOutcome(pageCount: pageCount, pngBytes: null);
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

  testWidgets('pages, print order and printer cards collapse and expand', (
    tester,
  ) async {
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
    await tester.ensureVisible(find.text('Print order'));
    await tester.tap(find.text('Print order'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Expand Print order'), findsOneWidget);

    // Printer collapses.
    await tester.ensureVisible(find.text('Printer').first);
    await tester.tap(find.text('Printer').first);
    await tester.pumpAndSettle();
    expect(find.text('Printer IP address'), findsNothing);
    expect(find.byTooltip('Expand Printer'), findsOneWidget);

    // Expanding again restores the content.
    await tester.ensureVisible(find.text('Pages to print'));
    await tester.tap(find.text('Pages to print'));
    await tester.pumpAndSettle();
    expect(find.text('Select all'), findsOneWidget);

    await tester.ensureVisible(find.text('Printer').first);
    await tester.tap(find.text('Printer').first);
    await tester.pumpAndSettle();
    expect(find.text('Printer IP address'), findsOneWidget);
  });

  testWidgets(
    'phone layout orders cards document, settings, pages, order, printer',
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
    },
  );

  testWidgets('phone cards span edge-to-edge while desktop keeps margins', (
    tester,
  ) async {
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

    final documentCard = find.ancestor(
      of: find.text('Document'),
      matching: find.byType(Card),
    );
    final phoneRect = tester.getRect(documentCard);
    expect(phoneRect.left, 0);
    expect(phoneRect.width, 400);

    // Desktop keeps the existing centered 1240 px content column.
    tester.view.physicalSize = const Size(1400, 1200);
    await tester.pumpAndSettle();
    final desktopRect = tester.getRect(documentCard);
    expect(desktopRect.left, 80);
    expect(desktopRect.width, 1240);
  });

  testWidgets('wide desktop layout uses a single column', (tester) async {
    tester.view.physicalSize = const Size(1400, 1800);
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

    // Pages to print lives inside the Settings card, not as a separate card.
    final settingsCard = find.ancestor(
      of: find.text('Settings'),
      matching: find.byType(Card),
    );
    expect(
      find.descendant(of: settingsCard, matching: find.text('Pages to print')),
      findsOneWidget,
    );

    // Below the file area the Settings card uses two columns:
    // print settings on the left, Pages to print on the right.
    final paper = tester.getTopLeft(find.text('Paper size'));
    final pagesHeader = tester.getTopLeft(find.text('Pages to print'));
    expect(pagesHeader.dx, greaterThan(paper.dx + 100));
    expect((pagesHeader.dy - paper.dy).abs(), lessThan(80));
    expect(
      find.descendant(of: settingsCard, matching: find.text('All pages')),
      findsOneWidget,
    );

    // Both Settings columns stretch to the same height.
    final leftHeight = tester
        .getSize(find.byKey(const ValueKey('print-settings-column')))
        .height;
    final rightColumn = tester.getRect(
      find.byKey(const ValueKey('pages-to-print-column')),
    );
    expect(leftHeight, rightColumn.height);

    // The page-number grid fills the remaining height of the Pages card
    // (card padding is 14 px) instead of stopping at a fixed height.
    final grid = tester.getRect(
      find.byKey(const ValueKey('pages-grid-sample.pdf')),
    );
    expect(grid.height, greaterThan(200));
    expect(grid.bottom, closeTo(rightColumn.bottom - 14, 1));
  });

  testWidgets('page grid fills the card and scrolls internally', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(
          initialFile: file,
          service: _FakePreviewService(pageCount: 120),
          bootstrapOnStart: false,
        ),
      ),
    );
    await _settleIo(tester);
    expect(tester.takeException(), isNull);

    final rightColumn = tester.getRect(
      find.byKey(const ValueKey('pages-to-print-column')),
    );
    final gridFinder = find.byKey(const ValueKey('pages-grid-sample.pdf'));
    final grid = tester.getRect(gridFinder);
    expect(grid.bottom, closeTo(rightColumn.bottom - 14, 1));

    // The grid wrapper itself is the scrollable viewport.
    final scrollable = find.descendant(
      of: find.byKey(const ValueKey('pages-grid-scroll-sample.pdf')),
      matching: find.byType(Scrollable),
    );
    expect(scrollable, findsOneWidget);

    // Scroll inside the grid to reach the last page without overflow.
    await tester.scrollUntilVisible(
      find.text('120'),
      300,
      scrollable: find.descendant(
        of: gridFinder,
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('120'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(
      tester.getRect(gridFinder).bottom,
      closeTo(rightColumn.bottom - 14, 1),
    );
  });
}
