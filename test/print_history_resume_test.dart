import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myprinter/models/print_job_record.dart';
import 'package:myprinter/models/print_options.dart';
import 'package:myprinter/services/print_service.dart';
import 'package:myprinter/ui/home_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePrintService extends PrintService {
  Set<int>? printedPages;
  PrintOptions? printedOptions;
  List<int> progressRemaining = [];

  @override
  Future<PreviewOutcome> preview({
    required File input,
    required PrintOptions options,
  }) async {
    return const PreviewOutcome(pageCount: 10, pngBytes: null);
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
    Future<void> Function(int sentPages, List<int> remainingPages)?
        onProgress,
  }) async {
    printedPages = pages == null ? null : {...pages};
    printedOptions = options;
    final order = options.orderFor(pages ?? const {});
    if (order.length > 1) {
      await onProgress?.call(1, order.sublist(1));
    }
    progressRemaining = order.length > 1 ? order.sublist(1) : const [];
    return PrintOutcome(responses: const [], pageCount: order.length, order: order);
  }
}

Finder _rangeField() => find.byWidgetPredicate(
      (widget) =>
          widget is TextField && widget.decoration?.labelText == 'Page range',
    );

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
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('print_history_resume_test_');
    file = File('${dir.path}/cached-lecture.pdf')
      ..writeAsStringSync('%PDF-1.4\n');
    final now = DateTime(2026, 12, 17, 10, 30);
    final record = PrintJobRecord(
      id: 'job-1',
      filePath: file.path,
      fileName: 'lecture.pdf',
      createdAt: now.subtract(const Duration(minutes: 10)),
      updatedAt: now,
      options: const PrintOptions(
        paper: PaperSize.letter,
        colorMode: ColorMode.color,
        copies: 2,
        reverse: true,
        pageRange: '2, 4, 6, 8, 10',
        selection: PageSelection.even,
        quality: PrintQuality.high,
        dpi: 600,
        pageNumbers: true,
      ),
      totalPages: 5,
      sentPages: 2,
      // Print order was 10, 8, 6, 4, 2; two pages were already sent.
      remainingPages: const [6, 4, 2],
      status: PrintJobStatus.failed,
      error: 'Part 2 of 3 failed: server-error-busy',
    );
    SharedPreferences.setMockInitialValues({
      'print_history_v1': jsonEncode([record.toJson()]),
    });
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  testWidgets('continue reloads remaining pages with editable saved settings',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final service = _FakePrintService();
    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(
          service: service,
          bootstrapOnStart: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Failed job is listed with its sent/remaining counts.
    expect(find.text('Print history'), findsOneWidget);
    expect(find.text('lecture.pdf'), findsOneWidget);
    expect(find.text('Failed'), findsOneWidget);
    expect(find.text('2 of 5 page(s) sent · 3 remaining'), findsOneWidget);

    final continueButton = find.text('Continue');
    await tester.ensureVisible(continueButton);
    await tester.tap(continueButton);
    await _settleIo(tester);

    // Remaining pages are loaded as a custom range, ready to edit.
    expect(find.text('Custom page range'), findsOneWidget);
    expect(_rangeField(), findsOneWidget);
    final field = tester.widget<TextField>(_rangeField());
    expect(field.controller?.text, '2, 4, 6');
    expect(find.text('3 of 10'), findsOneWidget);

    // Saved settings were restored and remain editable.
    final colorPicker =
        tester.widget<SegmentedButton<ColorMode>>(
            find.byType(SegmentedButton<ColorMode>));
    expect(colorPicker.selected, {ColorMode.color});
    final reverseSwitch = tester.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, 'Reverse page order'),
    );
    expect(reverseSwitch.value, isTrue);

    // Edit a setting before continuing: turn off reverse order.
    await tester.ensureVisible(find.text('Reverse page order'));
    await tester.tap(find.text('Reverse page order'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<SwitchListTile>(
            find.widgetWithText(SwitchListTile, 'Reverse page order'),
          )
          .value,
      isFalse,
    );

    // Print only the remaining pages with the edited setting.
    final printButton = find.widgetWithText(FilledButton, 'Print');
    await tester.ensureVisible(printButton);
    await tester.tap(printButton);
    await _settleIo(tester);

    expect(service.printedPages, {2, 4, 6});
    expect(service.printedOptions?.reverse, isFalse);
    expect(service.printedOptions?.colorMode, ColorMode.color);
    expect(service.printedOptions?.copies, 2);
    expect(service.printedOptions?.paper, PaperSize.letter);
    expect(service.printedOptions?.quality, PrintQuality.high);
    expect(service.printedOptions?.dpi, 600);
    expect(service.printedOptions?.pageNumbers, isTrue);

    // The same history entry is now completed and has no Continue button.
    expect(find.text('Completed'), findsOneWidget);
    expect(find.text('5 of 5 page(s) sent'), findsOneWidget);
    expect(find.text('Continue'), findsNothing);

    final prefs = await SharedPreferences.getInstance();
    final stored = jsonDecode(prefs.getString('print_history_v1')!) as List;
    expect(stored, hasLength(1));
    final saved = PrintJobRecord.fromJson(
      (stored.single as Map).cast<String, Object?>(),
    )!;
    expect(saved.id, 'job-1');
    expect(saved.status, PrintJobStatus.completed);
    expect(saved.remainingPages, isEmpty);
    expect(saved.options.reverse, isFalse);
  });

  testWidgets('continue is hidden for completed jobs and remove deletes it',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final done = PrintJobRecord(
      id: 'job-done',
      filePath: file.path,
      fileName: 'finished.pdf',
      createdAt: DateTime(2026, 12, 16, 9),
      updatedAt: DateTime(2026, 12, 16, 9, 5),
      options: const PrintOptions(),
      totalPages: 2,
      sentPages: 2,
      remainingPages: const [],
      status: PrintJobStatus.completed,
    );
    SharedPreferences.setMockInitialValues({
      'print_history_v1': jsonEncode([done.toJson()]),
    });

    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(service: _FakePrintService(), bootstrapOnStart: false),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('finished.pdf'), findsOneWidget);
    expect(find.text('Completed'), findsOneWidget);
    expect(find.text('Continue'), findsNothing);

    await tester.tap(find.byTooltip('Remove from history'));
    await tester.pumpAndSettle();
    expect(find.text('finished.pdf'), findsNothing);
    expect(find.text('Print history'), findsNothing);
  });

  testWidgets('missing source file shows a clear error on continue',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    file.deleteSync();

    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(service: _FakePrintService(), bootstrapOnStart: false),
      ),
    );
    await tester.pumpAndSettle();

    final continueButton = find.text('Continue');
    await tester.ensureVisible(continueButton);
    await tester.tap(continueButton);
    await _settleIo(tester);

    expect(find.textContaining('original file is no longer available'),
        findsOneWidget);
  });
}
