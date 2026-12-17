import 'print_options.dart';

enum PrintJobStatus {
  /// A job currently being sent by this app instance.
  printing,

  /// The app was closed or killed while a job was in progress.
  interrupted,

  /// The job stopped because of a printer/network error.
  failed,

  /// Every selected page was accepted by the printer.
  completed,
}

/// A persisted print attempt shown in Print history and used for resume.
///
/// [remainingPages] are the pages that have not yet been accepted by the
/// printer. Resuming loads exactly these pages, so already-sent pages are not
/// printed twice.
class PrintJobRecord {
  const PrintJobRecord({
    required this.id,
    required this.filePath,
    required this.fileName,
    required this.createdAt,
    required this.updatedAt,
    required this.options,
    required this.totalPages,
    required this.sentPages,
    required this.remainingPages,
    required this.status,
    this.error,
  });

  final String id;
  final String filePath;
  final String fileName;
  final DateTime createdAt;
  final DateTime updatedAt;
  final PrintOptions options;
  final int totalPages;
  final int sentPages;
  final List<int> remainingPages;
  final PrintJobStatus status;
  final String? error;

  bool get canResume =>
      status != PrintJobStatus.completed && remainingPages.isNotEmpty;

  PrintJobRecord copyWith({
    DateTime? updatedAt,
    PrintOptions? options,
    int? totalPages,
    int? sentPages,
    List<int>? remainingPages,
    PrintJobStatus? status,
    String? error,
  }) {
    return PrintJobRecord(
      id: id,
      filePath: filePath,
      fileName: fileName,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      options: options ?? this.options,
      totalPages: totalPages ?? this.totalPages,
      sentPages: sentPages ?? this.sentPages,
      remainingPages: remainingPages ?? this.remainingPages,
      status: status ?? this.status,
      error: error,
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'filePath': filePath,
        'fileName': fileName,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'options': _optionsToJson(options),
        'totalPages': totalPages,
        'sentPages': sentPages,
        'remainingPages': remainingPages,
        'status': status.name,
        'error': error,
      };

  static PrintJobRecord? fromJson(Map<String, Object?> json) {
    try {
      final options = _optionsFromJson(
        (json['options'] as Map?)?.cast<String, Object?>() ?? const {},
      );
      final remaining = (json['remainingPages'] as List?)
              ?.map((value) => (value as num).toInt())
              .toList() ??
          <int>[];
      final statusName = json['status'] as String?;
      final status = PrintJobStatus.values.firstWhere(
        (value) => value.name == statusName,
        orElse: () => PrintJobStatus.failed,
      );
      return PrintJobRecord(
        id: json['id'] as String? ?? '',
        filePath: json['filePath'] as String? ?? '',
        fileName: json['fileName'] as String? ?? 'Document',
        createdAt:
            DateTime.tryParse(json['createdAt'] as String? ?? '') ??
                DateTime.now(),
        updatedAt:
            DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
                DateTime.now(),
        options: options,
        totalPages: (json['totalPages'] as num?)?.toInt() ?? remaining.length,
        sentPages: (json['sentPages'] as num?)?.toInt() ?? 0,
        remainingPages: remaining,
        status: status,
        error: json['error'] as String?,
      );
    } catch (_) {
      return null;
    }
  }
}

Map<String, Object?> _optionsToJson(PrintOptions options) => {
      'printerHost': options.printerHost,
      'printerPort': options.printerPort,
      'printerPath': options.printerPath,
      'paper': options.paper.label,
      'colorMode': options.colorMode.name,
      'copies': options.copies,
      'reverse': options.reverse,
      'pageRange': options.pageRange,
      'selection': options.selection.name,
      'quality': options.quality.name,
      'dpi': options.dpi,
      'secure': options.secure,
      'pageNumbers': options.pageNumbers,
    };

PrintOptions _optionsFromJson(Map<String, Object?> json) {
  final paperLabel = json['paper'] as String?;
  final paper = PaperSize.values.firstWhere(
    (value) => value.label == paperLabel,
    orElse: () => PaperSize.a4,
  );
  return PrintOptions(
    printerHost: json['printerHost'] as String? ?? '192.168.18.45',
    printerPort: (json['printerPort'] as num?)?.toInt() ?? 631,
    printerPath: json['printerPath'] as String? ?? '/ipp/print',
    paper: paper,
    colorMode: _enumValue(
      ColorMode.values,
      json['colorMode'] as String?,
      ColorMode.monochrome,
    ),
    copies: (json['copies'] as num?)?.toInt() ?? 1,
    reverse: json['reverse'] as bool? ?? false,
    pageRange: json['pageRange'] as String? ?? '',
    selection: _enumValue(
      PageSelection.values,
      json['selection'] as String?,
      PageSelection.all,
    ),
    quality: _enumValue(
      PrintQuality.values,
      json['quality'] as String?,
      PrintQuality.normal,
    ),
    dpi: (json['dpi'] as num?)?.toInt() ?? 300,
    secure: json['secure'] as bool? ?? true,
    pageNumbers: json['pageNumbers'] as bool? ?? false,
  );
}

T _enumValue<T extends Enum>(List<T> values, String? name, T fallback) {
  for (final value in values) {
    if (value.name == name) return value;
  }
  return fallback;
}
