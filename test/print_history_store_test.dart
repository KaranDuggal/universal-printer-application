import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:myprinter/models/print_job_record.dart';
import 'package:myprinter/models/print_options.dart';
import 'package:myprinter/services/print_history_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

PrintJobRecord _record(
  String id, {
  PrintJobStatus status = PrintJobStatus.failed,
  List<int> remaining = const [3, 4],
  DateTime? updatedAt,
}) {
  final now = updatedAt ?? DateTime(2026, 12, 17, 12);
  return PrintJobRecord(
    id: id,
    filePath: '/tmp/$id.pdf',
    fileName: '$id.pdf',
    createdAt: now.subtract(const Duration(minutes: 5)),
    updatedAt: now,
    options: const PrintOptions(
      printerHost: '10.0.0.9',
      paper: PaperSize.letter,
      colorMode: ColorMode.color,
      copies: 2,
      reverse: true,
      pageRange: '1-4',
      selection: PageSelection.custom,
      quality: PrintQuality.high,
      dpi: 600,
      secure: false,
      pageNumbers: true,
    ),
    totalPages: 4,
    sentPages: 2,
    remainingPages: remaining,
    status: status,
    error: 'paper jam',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('record survives JSON round-trip including options', () {
    final original = _record('a');
    final restored = PrintJobRecord.fromJson(
      jsonDecode(jsonEncode(original.toJson())) as Map<String, Object?>,
    )!;
    expect(restored.id, 'a');
    expect(restored.fileName, 'a.pdf');
    expect(restored.status, PrintJobStatus.failed);
    expect(restored.totalPages, 4);
    expect(restored.sentPages, 2);
    expect(restored.remainingPages, [3, 4]);
    expect(restored.error, 'paper jam');
    expect(restored.options.printerHost, '10.0.0.9');
    expect(restored.options.paper, PaperSize.letter);
    expect(restored.options.colorMode, ColorMode.color);
    expect(restored.options.copies, 2);
    expect(restored.options.reverse, isTrue);
    expect(restored.options.selection, PageSelection.custom);
    expect(restored.options.pageRange, '1-4');
    expect(restored.options.quality, PrintQuality.high);
    expect(restored.options.dpi, 600);
    expect(restored.options.secure, isFalse);
    expect(restored.options.pageNumbers, isTrue);
  });

  test('corrupt history is ignored instead of crashing', () async {
    SharedPreferences.setMockInitialValues({'print_history_v1': 'not json'});
    expect(await PrintHistoryStore().load(markInterrupted: true), isEmpty);
  });

  test('saveAll keeps the 8 most recent records', () async {
    final store = PrintHistoryStore();
    final records = [
      for (var i = 0; i < 10; i++)
        _record('r$i', updatedAt: DateTime(2026, 12, 17, 12, i)),
    ];
    await store.saveAll(records);
    final loaded = await store.load();
    expect(loaded, hasLength(8));
    expect(loaded.first.id, 'r9');
    expect(loaded.last.id, 'r2');
  });

  test('loading converts a stale printing job to interrupted and saves it',
      () async {
    final store = PrintHistoryStore();
    await store.saveAll([
      _record('live', status: PrintJobStatus.printing),
      _record('done', status: PrintJobStatus.completed, remaining: const []),
    ]);

    final loaded = await store.load(markInterrupted: true);
    expect(loaded.firstWhere((r) => r.id == 'live').status,
        PrintJobStatus.interrupted);
    expect(loaded.firstWhere((r) => r.id == 'live').canResume, isTrue);
    expect(loaded.firstWhere((r) => r.id == 'done').canResume, isFalse);

    // The change was persisted, so a normal load also sees interrupted.
    final again = await PrintHistoryStore().load();
    expect(again.firstWhere((r) => r.id == 'live').status,
        PrintJobStatus.interrupted);
  });

  test('completed jobs cannot be resumed', () {
    final done = _record('done',
        status: PrintJobStatus.completed, remaining: const []);
    expect(done.canResume, isFalse);
    expect(_record('failed').canResume, isTrue);
  });
}
