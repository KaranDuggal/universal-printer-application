import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/print_job_record.dart';

/// Persists a small list of recent print jobs so an unfinished job can be
/// resumed after the app is restarted.
class PrintHistoryStore {
  static const _key = 'print_history_v1';
  static const _maxRecords = 8;

  Future<List<PrintJobRecord>> load({bool markInterrupted = false}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null || raw.isEmpty) return [];

      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      final records = <PrintJobRecord>[];
      for (final item in decoded) {
        if (item is Map) {
          final record =
              PrintJobRecord.fromJson(item.cast<String, Object?>());
          if (record != null && record.id.isNotEmpty && record.filePath.isNotEmpty) {
            records.add(record);
          }
        }
      }
      records.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

      if (markInterrupted) {
        var changed = false;
        for (var i = 0; i < records.length; i++) {
          if (records[i].status == PrintJobStatus.printing) {
            records[i] = records[i].copyWith(
              status: PrintJobStatus.interrupted,
              updatedAt: DateTime.now(),
            );
            changed = true;
          }
        }
        if (changed) await saveAll(records);
      }
      return records;
    } catch (_) {
      // History is a convenience; never block app startup on it.
      return [];
    }
  }

  Future<void> saveAll(List<PrintJobRecord> records) async {
    try {
      final sorted = [...records]
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      final trimmed = sorted.take(_maxRecords).toList();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key,
        jsonEncode([for (final record in trimmed) record.toJson()]),
      );
    } catch (_) {
      // Ignore storage failures.
    }
  }
}
