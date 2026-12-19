import 'dart:io';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myprinter/models/print_options.dart';
import 'package:myprinter/services/print_service.dart';
import 'package:myprinter/ui/home_page.dart';

class _FakeMultiService extends PrintService {
  final List<({String name, Set<int> pages, PrintOptions options})> printed =
      <({String name, Set<int> pages, PrintOptions options})>[];

  @override
  Future<PreviewOutcome> preview({
    required File input,
    required PrintOptions options,
  }) async {
    final name = input.path.split(Platform.pathSeparator).last;
    return PreviewOutcome(
      pageCount: name.startsWith('first') ? 2 : 3,
      pngBytes: null,
    );
  }

  @override
  Future<Uint8List?> previewPage({
    required File input,
    required PrintOptions options,
    required int page,
  }) async {
    return null;
  }

  @override
  Future<PrinterInfo> probe(PrintOptions options) async {
    return const PrinterInfo(
      makeAndModel: 'Test Printer',
      state: 'idle',
      reasons: 'none',
      supportsDuplex: true,
    );
  }

  @override
  Future<PrintOutcome> print({
    required File input,
    required PrintOptions options,
    Set<int>? pages,
    required void Function(String stage) onStage,
    Future<void> Function(int sentPages, List<int> remainingPages)? onProgress,
  }) async {
    final name = input.path.split(Platform.pathSeparator).last;
    final selected = {...?pages};
    printed.add((name: name, pages: selected, options: options));
    final order = options.orderFor(selected);
    return PrintOutcome(
      responses: const [],
      pageCount: order.length,
      order: order,
    );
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

Future<void> _sendDropMessage(
  WidgetTester tester,
  String method,
  Object? args,
) async {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final completer = <ByteData?>[];
  await messenger.handlePlatformMessage(
    'desktop_drop',
    const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
    (data) => completer.add(data),
  );
}

Future<void> _dropFiles(WidgetTester tester, List<File> files) async {
  final target = tester.getRect(find.byType(DropTarget).first);
  final point = target.center;
  await _sendDropMessage(tester, 'entered', [point.dx, point.dy]);
  await tester.pumpAndSettle();
  await _sendDropMessage(tester, 'performOperation', [
    for (final file in files) file.path,
  ]);
  await _settleIo(tester);
}

void main() {
  late Directory dir;
  late File first;
  late File second;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('multi_file_test_');
    first = File('${dir.path}${Platform.pathSeparator}first.pdf')
      ..writeAsStringSync('%PDF-1.4\n');
    second = File('${dir.path}${Platform.pathSeparator}second.pdf')
      ..writeAsStringSync('%PDF-1.4\n');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  testWidgets(
    'dropping multiple files lists them and previews the active file',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          home: HomePage(service: _FakeMultiService(), bootstrapOnStart: false),
        ),
      );
      await tester.pumpAndSettle();

      await _dropFiles(tester, [first, second]);

      expect(find.text('first.pdf'), findsWidgets);
      expect(find.text('second.pdf'), findsWidgets);
      expect(find.text('2 files · 5 pages total'), findsOneWidget);
      expect(find.text('2 of 2'), findsOneWidget);
      expect(find.text('Add files'), findsOneWidget);

      // Preview tab shows only the active file and lists every uploaded file.
      await tester.tap(find.text('PDF preview'));
      await tester.pumpAndSettle();
      expect(find.text('2 files'), findsNothing);
      expect(find.text('Change'), findsNothing);
      expect(find.text('Document'), findsNothing);
      expect(
        find.text('first.pdf · 2 page(s) · scroll vertically'),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('preview-file-first.pdf')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('preview-file-second.pdf')),
        findsOneWidget,
      );
      expect(find.text('first.pdf · Page 1'), findsOneWidget);
      expect(find.text('first.pdf · Page 2'), findsOneWidget);
      expect(find.text('second.pdf · Page 1'), findsNothing);
      expect(find.text('Selected for printing'), findsWidgets);

      // Switching file directly from the preview selector changes the preview.
      await tester.tap(find.byKey(const ValueKey('preview-file-second.pdf')));
      await tester.pumpAndSettle();
      expect(
        find.text('second.pdf · 3 page(s) · scroll vertically'),
        findsNothing,
      );
      expect(find.text('second.pdf · Page 1'), findsOneWidget);
      expect(find.text('second.pdf · Page 3'), findsOneWidget);
      expect(find.text('first.pdf · Page 1'), findsNothing);

      // Removing a file drops its pages from the selection and preview.
      await tester.tap(find.text('Print'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('Remove second.pdf'));
      await tester.tap(find.byTooltip('Remove second.pdf'));
      await tester.pumpAndSettle();
      expect(find.text('second.pdf'), findsNothing);
      expect(find.text('first.pdf'), findsWidgets);
      expect(find.text('2 of 2'), findsOneWidget);
    },
  );

  testWidgets('prints documents one after another in list order', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final service = _FakeMultiService();
    await tester.pumpWidget(
      MaterialApp(home: HomePage(service: service, bootstrapOnStart: false)),
    );
    await tester.pumpAndSettle();

    await _dropFiles(tester, [first, second]);

    final printButton = find.widgetWithText(FilledButton, 'Print');
    await tester.ensureVisible(printButton);
    await tester.tap(printButton);
    await _settleIo(tester);

    expect(service.printed, hasLength(2));
    expect(service.printed[0].name, 'first.pdf');
    expect(service.printed[0].pages, {1, 2});
    expect(service.printed[1].name, 'second.pdf');
    expect(service.printed[1].pages, {1, 2, 3});
    expect(
      find.textContaining('Sent 5 page(s) from 2 file(s)'),
      findsOneWidget,
    );
    expect(find.text('Completed'), findsNWidgets(2));
  });

  testWidgets('multiple files fit on a narrow phone screen', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(service: _FakeMultiService(), bootstrapOnStart: false),
      ),
    );
    await tester.pumpAndSettle();

    await _dropFiles(tester, [first, second]);

    expect(tester.takeException(), isNull);
    expect(find.text('first.pdf'), findsWidgets);
    expect(find.text('second.pdf'), findsWidgets);

    await tester.tap(find.text('PDF preview'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('preview-file-strip')), findsOneWidget);
  });

  testWidgets('each file has independent page settings and select all/clear', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final service = _FakeMultiService();
    await tester.pumpWidget(
      MaterialApp(home: HomePage(service: service, bootstrapOnStart: false)),
    );
    await tester.pumpAndSettle();

    await _dropFiles(tester, [first, second]);
    // First file is active by default and its Pages to print panel lives
    // inside the Settings card.
    expect(find.text('2 of 2'), findsOneWidget);
    expect(find.byType(DropdownButtonFormField<PageSelection>), findsOneWidget);

    Future<void> selectFile(String name) async {
      final chip = find.byKey(ValueKey('settings-file-$name'));
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();
    }

    // File 1: Odd pages only -> 1 of 2. File 2 stays at all 3 pages.
    await tester.ensureVisible(
      find.byType(DropdownButtonFormField<PageSelection>),
    );
    await tester.tap(find.byType(DropdownButtonFormField<PageSelection>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Odd pages only').last);
    await tester.pumpAndSettle();
    expect(find.text('1 of 2'), findsOneWidget);

    // Selecting file 2 (from the Settings file chips) shows its own pages.
    await selectFile('second.pdf');
    expect(find.text('3 of 3'), findsOneWidget);

    // Clear only file 2's selection.
    final clearSecond = find.byKey(const ValueKey('doc-clear-second.pdf'));
    await tester.ensureVisible(clearSecond);
    await tester.tap(clearSecond);
    await tester.pumpAndSettle();
    expect(find.text('0 of 3'), findsOneWidget);

    // Select all only file 2 again, then use a custom range on file 2.
    final selectAllSecond = find.byKey(
      const ValueKey('doc-select-all-second.pdf'),
    );
    await tester.ensureVisible(selectAllSecond);
    await tester.tap(selectAllSecond);
    await tester.pumpAndSettle();
    expect(find.text('3 of 3'), findsOneWidget);

    final secondSelector = find.byType(DropdownButtonFormField<PageSelection>);
    await tester.ensureVisible(secondSelector);
    await tester.tap(secondSelector);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Custom page range').last);
    await tester.pumpAndSettle();

    final rangeField = find.byKey(const ValueKey('doc-range-second.pdf'));
    await tester.ensureVisible(rangeField);
    await tester.enterText(rangeField, '2-3');
    await tester.pumpAndSettle();
    expect(find.text('2 of 3'), findsOneWidget);

    // Selecting file 1 again (via its Document row) retains its own settings.
    final firstRow = find.byKey(const ValueKey('document-row-first.pdf'));
    await tester.ensureVisible(firstRow);
    await tester.tap(firstRow);
    await tester.pumpAndSettle();
    expect(find.text('1 of 2'), findsOneWidget);

    // Print sends each file with its own page selection.
    await tester.tap(find.widgetWithText(FilledButton, 'Print'));
    await _settleIo(tester);

    expect(service.printed, hasLength(2));
    expect(service.printed[0].name, 'first.pdf');
    expect(service.printed[0].pages, {1});
    expect(service.printed[1].name, 'second.pdf');
    expect(service.printed[1].pages, {2, 3});
  });

  testWidgets('each file keeps independent full print settings', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final service = _FakeMultiService();
    await tester.pumpWidget(
      MaterialApp(home: HomePage(service: service, bootstrapOnStart: false)),
    );
    await tester.pumpAndSettle();

    await _dropFiles(tester, [first, second]);

    // Select file 1 in the per-file Settings selector.
    final firstChip = find.byKey(const ValueKey('settings-file-first.pdf'));
    await tester.ensureVisible(firstChip);
    await tester.tap(firstChip);
    await tester.pumpAndSettle();

    var panel = find.byKey(const ValueKey('settings-panel-0-first.pdf'));
    expect(panel, findsOneWidget);

    // File 1: A5, Color, 3 copies, reverse on, High quality, page numbers on.
    await tester.ensureVisible(find.byType(DropdownButtonFormField<PaperSize>));
    await tester.tap(find.byType(DropdownButtonFormField<PaperSize>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('A5').last);
    await tester.pumpAndSettle();

    final colorControl = find.descendant(
      of: find.byType(SegmentedButton<ColorMode>),
      matching: find.text('Color'),
    );
    await tester.ensureVisible(colorControl);
    await tester.tap(colorControl);
    await tester.pumpAndSettle();

    final addCopy = find.descendant(
      of: panel,
      matching: find.byIcon(Icons.add_rounded),
    );
    await tester.ensureVisible(addCopy);
    await tester.tap(addCopy);
    await tester.pumpAndSettle();
    await tester.tap(addCopy);
    await tester.pumpAndSettle();

    final reverseTile = find.descendant(
      of: panel,
      matching: find.widgetWithText(SwitchListTile, 'Reverse page order'),
    );
    await tester.ensureVisible(reverseTile);
    await tester.tap(reverseTile);
    await tester.pumpAndSettle();

    final qualityField = find.byType(DropdownButtonFormField<PrintQuality>);
    await tester.ensureVisible(qualityField);
    await tester.tap(qualityField);
    await tester.pumpAndSettle();
    await tester.tap(find.text('High · 600 dpi').last);
    await tester.pumpAndSettle();

    final pageNumbersTile = find.descendant(
      of: panel,
      matching: find.widgetWithText(SwitchListTile, 'Page numbers'),
    );
    await tester.ensureVisible(pageNumbersTile);
    await tester.tap(pageNumbersTile);
    await tester.pumpAndSettle();

    // Switch to file 2: its panel still shows the defaults (A4, B&W, 1 copy,
    // normal quality), independent of file 1's changes.
    final secondChip = find.byKey(const ValueKey('settings-file-second.pdf'));
    await tester.ensureVisible(secondChip);
    await tester.tap(secondChip);
    await tester.pumpAndSettle();
    panel = find.byKey(const ValueKey('settings-panel-1-second.pdf'));
    expect(panel, findsOneWidget);
    expect(find.descendant(of: panel, matching: find.text('A4')), findsWidgets);
    expect(
      find.descendant(of: panel, matching: find.text('Normal · 300 dpi')),
      findsWidgets,
    );

    // Change file 2 only: Letter, High quality.
    await tester.tap(find.byType(DropdownButtonFormField<PaperSize>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Letter').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<PrintQuality>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('High · 600 dpi').last);
    await tester.pumpAndSettle();

    // Print sends each file with its own full options.
    await tester.tap(find.widgetWithText(FilledButton, 'Print'));
    await _settleIo(tester);

    expect(service.printed, hasLength(2));
    final firstOptions = service.printed[0].options;
    expect(service.printed[0].name, 'first.pdf');
    expect(firstOptions.paper.label, 'A5');
    expect(firstOptions.colorMode, ColorMode.color);
    expect(firstOptions.copies, 3);
    expect(firstOptions.reverse, isTrue);
    expect(firstOptions.quality, PrintQuality.high);
    expect(firstOptions.dpi, 600);
    expect(firstOptions.pageNumbers, isTrue);

    final secondOptions = service.printed[1].options;
    expect(service.printed[1].name, 'second.pdf');
    expect(secondOptions.paper.label, 'Letter');
    expect(secondOptions.colorMode, ColorMode.monochrome);
    expect(secondOptions.copies, 1);
    expect(secondOptions.reverse, isFalse);
    expect(secondOptions.quality, PrintQuality.high);
    expect(secondOptions.dpi, 600);
    expect(secondOptions.pageNumbers, isFalse);
  });

  testWidgets('preview follows the file selected in Print settings', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(service: _FakeMultiService(), bootstrapOnStart: false),
      ),
    );
    await tester.pumpAndSettle();
    await _dropFiles(tester, [first, second]);

    // Select the second file in Print settings.
    final secondChip = find.byKey(const ValueKey('settings-file-second.pdf'));
    await tester.ensureVisible(secondChip);
    await tester.tap(secondChip);
    await tester.pumpAndSettle();

    // Preview opens on the currently active file, not the first one.
    await tester.tap(find.text('PDF preview'));
    await tester.pumpAndSettle();
    expect(
      find.text('second.pdf · 3 page(s) · scroll vertically'),
      findsNothing,
    );
    expect(find.text('second.pdf · Page 1'), findsOneWidget);
    expect(find.text('first.pdf · Page 1'), findsNothing);

    // Switch to the first file from the preview selector, then return to
    // Print: the shared active selection has updated to the first file too.
    await tester.tap(find.byKey(const ValueKey('preview-file-first.pdf')));
    await tester.pumpAndSettle();
    expect(find.text('first.pdf · Page 1'), findsOneWidget);
    expect(find.text('second.pdf · Page 1'), findsNothing);

    await tester.tap(find.text('Print'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('settings-panel-0-first.pdf')),
      findsOneWidget,
    );

    // Selecting another file from the Document row syncs the preview again.
    final secondRow = find.byKey(const ValueKey('document-row-second.pdf'));
    await tester.ensureVisible(secondRow);
    await tester.tap(secondRow);
    await tester.pumpAndSettle();
    await tester.tap(find.text('PDF preview'));
    await tester.pumpAndSettle();
    expect(find.text('second.pdf · Page 1'), findsOneWidget);
  });

  testWidgets('sync toggle applies one settings set to every file', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 2800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final service = _FakeMultiService();
    await tester.pumpWidget(
      MaterialApp(home: HomePage(service: service, bootstrapOnStart: false)),
    );
    await tester.pumpAndSettle();

    await _dropFiles(tester, [first, second]);

    Future<void> selectFile(String name) async {
      final chip = find.byKey(ValueKey('settings-file-$name'));
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();
    }

    Future<void> choose<T>(String option) async {
      final field = find.byType(DropdownButtonFormField<T>);
      await tester.ensureVisible(field);
      await tester.tap(field);
      await tester.pumpAndSettle();
      await tester.tap(find.text(option).last);
      await tester.pumpAndSettle();
    }

    // File 1: A5 + Odd pages only (1 of 2). File 2: cleared (0 of 3).
    await choose<PaperSize>('A5');
    await choose<PageSelection>('Odd pages only');
    expect(find.text('1 of 2'), findsOneWidget);

    await selectFile('second.pdf');
    final clearSecond = find.byKey(const ValueKey('doc-clear-second.pdf'));
    await tester.ensureVisible(clearSecond);
    await tester.tap(clearSecond);
    await tester.pumpAndSettle();
    expect(find.text('0 of 3'), findsOneWidget);

    // Source = file 1, then enable sync. It overrides file 2's empty
    // selection with the shared Odd pages filter.
    await selectFile('first.pdf');
    final syncTile = find.byKey(const ValueKey('sync-all-settings'));
    await tester.ensureVisible(syncTile);
    await tester.tap(syncTile);
    await tester.pumpAndSettle();

    await selectFile('second.pdf');
    expect(find.text('2 of 3'), findsOneWidget);

    // Changes on file 2 propagate to file 1.
    await choose<PaperSize>('Letter');
    await choose<PrintQuality>('High · 600 dpi');
    await choose<PageSelection>('All pages');

    final colorControl = find.descendant(
      of: find.byType(SegmentedButton<ColorMode>),
      matching: find.text('Color'),
    );
    await tester.ensureVisible(colorControl);
    await tester.tap(colorControl);
    await tester.pumpAndSettle();

    final secondPanel = find.byKey(
      const ValueKey('settings-panel-1-second.pdf'),
    );
    final addCopy = find.descendant(
      of: secondPanel,
      matching: find.byIcon(Icons.add_rounded),
    );
    await tester.ensureVisible(addCopy);
    await tester.tap(addCopy);
    await tester.pumpAndSettle();

    await selectFile('first.pdf');
    final firstPanel = find.byKey(const ValueKey('settings-panel-0-first.pdf'));
    expect(
      find.descendant(of: firstPanel, matching: find.text('Letter')),
      findsWidgets,
    );
    expect(
      find.descendant(of: firstPanel, matching: find.text('High · 600 dpi')),
      findsWidgets,
    );

    // Page selection changes also stay synced: Clear then Select all.
    final clearFirst = find.byKey(const ValueKey('doc-clear-first.pdf'));
    await tester.ensureVisible(clearFirst);
    await tester.tap(clearFirst);
    await tester.pumpAndSettle();
    expect(find.text('0 of 2'), findsOneWidget);

    await selectFile('second.pdf');
    expect(find.text('0 of 3'), findsOneWidget);
    final selectAllSecond = find.byKey(
      const ValueKey('doc-select-all-second.pdf'),
    );
    await tester.ensureVisible(selectAllSecond);
    await tester.tap(selectAllSecond);
    await tester.pumpAndSettle();
    expect(find.text('3 of 3'), findsOneWidget);

    await selectFile('first.pdf');
    expect(find.text('2 of 2'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Print'));
    await _settleIo(tester);

    expect(service.printed, hasLength(2));
    expect(service.printed[0].name, 'first.pdf');
    expect(service.printed[0].pages, {1, 2});
    expect(service.printed[1].name, 'second.pdf');
    expect(service.printed[1].pages, {1, 2, 3});
    for (final item in service.printed) {
      final options = item.options;
      expect(options.paper.label, 'Letter');
      expect(options.quality, PrintQuality.high);
      expect(options.dpi, 600);
      expect(options.colorMode, ColorMode.color);
      expect(options.copies, 2);
      expect(options.selection, PageSelection.all);
      expect(options.pageRange, '');
    }
  });

  testWidgets('settings file selector is a single-row horizontal strip', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final files = [
      for (final name in [
        'annual-report-2025.pdf',
        'budget-forecast.pdf',
        'meeting-notes.pdf',
        'project-plan.pdf',
      ])
        File('${dir.path}${Platform.pathSeparator}$name')
          ..writeAsStringSync('%PDF-1.4\n'),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(service: _FakeMultiService(), bootstrapOnStart: false),
      ),
    );
    await tester.pumpAndSettle();
    await _dropFiles(tester, files);

    expect(tester.takeException(), isNull);
    final strip = find.byKey(const ValueKey('settings-file-strip'));
    expect(strip, findsOneWidget);
    expect(
      find.ancestor(of: strip, matching: find.byType(Scrollbar)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: strip, matching: find.byType(Scrollable)),
      findsOneWidget,
    );

    // All chips stay on one row and keep their natural width (no wrapping or
    // shrinking), overflowing into horizontal scroll rather than stacking.
    final chips = [
      for (final file in files)
        find.byKey(
          ValueKey(
            'settings-file-${file.path.split(Platform.pathSeparator).last}',
          ),
        ),
    ];
    final firstRect = tester.getRect(chips.first);
    for (final chip in chips) {
      expect(chip, findsOneWidget);
      final rect = tester.getRect(chip);
      expect(rect.top, closeTo(firstRect.top, 0.5));
      expect(rect.width, greaterThan(100));
    }
    expect(tester.getRect(chips.last).left, greaterThan(360));

    // Vertical mouse-wheel scrolling over the strip scrolls it horizontally.
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: strip, matching: find.byType(Scrollable)),
    );
    expect(scrollable.position.pixels, 0);
    await tester.ensureVisible(strip);
    await tester.pumpAndSettle();
    final pageScrollable = tester.state<ScrollableState>(
      find.ancestor(of: strip, matching: find.byType(Scrollable)).first,
    );
    final pageOffsetBefore = pageScrollable.position.pixels;
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    final center = tester.getCenter(strip);
    await tester.sendEventToBinding(pointer.hover(center));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 80)));
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, greaterThan(0));
    // The vertical page must not scroll while the wheel is over the strip.
    expect(pageScrollable.position.pixels, pageOffsetBefore);
    expect(tester.takeException(), isNull);
  });

  testWidgets('preview file strip scrolls horizontally with mouse wheel', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final files = [
      for (final name in [
        'annual-report-2025.pdf',
        'budget-forecast.pdf',
        'meeting-notes.pdf',
        'project-plan.pdf',
      ])
        File('${dir.path}${Platform.pathSeparator}$name')
          ..writeAsStringSync('%PDF-1.4\n'),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(service: _FakeMultiService(), bootstrapOnStart: false),
      ),
    );
    await tester.pumpAndSettle();
    await _dropFiles(tester, files);

    await tester.tap(find.text('PDF preview'));
    await tester.pumpAndSettle();

    final strip = find.byKey(const ValueKey('preview-file-strip'));
    expect(strip, findsOneWidget);
    expect(
      find.ancestor(of: strip, matching: find.byType(Scrollbar)),
      findsOneWidget,
    );
    final horizontal = tester.state<ScrollableState>(
      find.descendant(of: strip, matching: find.byType(Scrollable)),
    );
    expect(horizontal.position.pixels, 0);

    // No file summary/change controls remain on the preview tab.
    expect(find.text('4 files'), findsNothing);
    expect(find.text('Change'), findsNothing);
    expect(find.byIcon(Icons.swap_horiz), findsNothing);

    // On a narrow phone the page-settings action is a compact icon button on
    // the same row as the chips, not wrapped below them, so chips keep width.
    final settingsButton = find.byKey(const ValueKey('preview-page-settings'));
    expect(settingsButton, findsOneWidget);
    expect(find.text('Print settings'), findsNothing);
    expect(tester.getRect(settingsButton).left, greaterThan(300));
    expect(
      tester.getRect(settingsButton).top,
      closeTo(tester.getRect(strip).top, 8),
    );
    expect(tester.getRect(strip).width, greaterThan(250));

    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(tester.getCenter(strip)));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 80)));
    await tester.pumpAndSettle();
    expect(horizontal.position.pixels, greaterThan(0));
    expect(tester.takeException(), isNull);
  });
}
