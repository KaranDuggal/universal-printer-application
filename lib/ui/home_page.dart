import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../models/print_job_record.dart';
import '../models/print_options.dart';
import '../services/gs_service.dart';
import '../services/incoming_file.dart';
import '../services/print_history_store.dart';
import '../services/print_keep_alive.dart';
import '../services/print_service.dart';
import '../services/render_service.dart';
import 'duplex_guide_dialog.dart';

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    this.onToggleTheme,
    this.initialFile,
    this.service,
    this.bootstrapOnStart = true,
  });

  /// Switches between light and dark mode; the parent persists the choice.
  final VoidCallback? onToggleTheme;

  /// A file handed to the app by the desktop environment ("Open with").
  final File? initialFile;

  /// Overridable for tests; the app uses the default service.
  final PrintService? service;

  /// Tests can disable the startup tool check / automatic probe.
  final bool bootstrapOnStart;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage>
    with SingleTickerProviderStateMixin {
  late final PrintService _service = widget.service ?? PrintService();
  late final TabController _tabs;
  final TextEditingController _hostController = TextEditingController(
    text: '192.168.18.45',
  );
  final TextEditingController _rangeController = TextEditingController();

  PrintOptions _options = const PrintOptions();
  final List<_Document> _documents = <_Document>[];
  int? _activeDocument;
  final ScrollController _previewScrollController = ScrollController();
  final ScrollController _settingsFileScrollController = ScrollController();
  double _previewZoom = 1.0;
  static const double _minPreviewZoom = 0.5;
  static const double _maxPreviewZoom = 3.0;
  static const double _previewZoomStep = 0.25;
  static const double _compactBreakpoint = 620;

  bool _isCompact(BuildContext context) =>
      MediaQuery.sizeOf(context).width < _compactBreakpoint;

  bool get _hasFiles => _documents.isNotEmpty;

  int get _totalSelectedPages =>
      _documents.fold(0, (sum, doc) => sum + doc.selectedPages.length);

  int get _totalPages =>
      _documents.fold(0, (sum, doc) => sum + (doc.pageCount ?? 0));

  bool get _hasPrintablePages => _documents.any(
    (doc) => doc.pageCount != null && doc.selectedPages.isNotEmpty,
  );

  bool _busy = false;
  String _stage = '';
  String? _error;
  String? _success;

  /// Rolling in-app log, copied with the error so problems can be reported.
  final List<String> _logs = <String>[];

  PrinterInfo? _printer;
  String? _printerError;
  bool _checkingPrinter = false;
  bool _duplexGuideShown = false;
  bool _draggingFile = false;
  bool _syncAllSettings = false;

  final PrintHistoryStore _historyStore = PrintHistoryStore();
  List<PrintJobRecord> _history = <PrintJobRecord>[];

  /// Set when continuing a job from history so its record is updated instead
  /// of a new one being added.
  String? _jobId;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
    if (widget.bootstrapOnStart) _bootstrap();
    _loadHistory();
    _listenForIncomingFiles();
    final initial = widget.initialFile;
    if (initial != null) {
      _log('Opened from file manager: ${initial.path}');
      _openFile(initial, initial.uri.pathSegments.last);
    }
  }

  /// Handles files opened via Android's "Open with" / "Share" sheets.
  void _listenForIncomingFiles() {
    IncomingFile.listen((file) {
      if (!mounted) return;
      _log('Received file from Android: ${file.path}');
      _openFile(file, file.uri.pathSegments.last);
    });
    IncomingFile.initial()
        .then((file) async {
          if (file == null || !mounted) return;
          _log('Opened file from Android: ${file.path}');
          await _openFile(file, file.uri.pathSegments.last);
        })
        .catchError((Object e) {
          _log('Could not read incoming file: $e');
        });
  }

  @override
  void dispose() {
    _tabs.dispose();
    _previewScrollController.dispose();
    _settingsFileScrollController.dispose();
    _hostController.dispose();
    _rangeController.dispose();
    for (final doc in _documents) {
      doc.dispose();
    }
    super.dispose();
  }

  Future<void> _bootstrap() async {
    _log('App started');
    final renderer = RenderService.instance;
    _log('Renderer: ${renderer.backendName}');
    if (renderer.usesExternalTools) {
      final tools = await GhostscriptService.checkTools();
      if (!mounted) return;
      final missing = tools.entries.where((e) => !e.value).map((e) => e.key);
      if (missing.isNotEmpty) {
        _log('Missing tools: ${missing.join(', ')}');
        final hint = Platform.isWindows
            ? 'Install Ghostscript and Poppler for Windows and add them to PATH.'
            : 'Install Ghostscript and poppler-utils.';
        setState(
          () => _error = 'Missing required tools: ${missing.join(', ')}. $hint',
        );
        return;
      }
      _log('Ghostscript and poppler found');
    }
    await _probe();
  }

  Future<void> _probe() async {
    setState(() {
      _checkingPrinter = true;
      _printerError = null;
    });
    _log('Checking printer at ${_options.printerUri}');
    try {
      final info = await _service.probe(_options);
      if (!mounted) return;
      final duplex = switch (info.supportsDuplex) {
        true => 'automatic duplex supported',
        false => 'automatic duplex not supported',
        null => 'duplex support unknown',
      };
      _log(
        'Printer online: ${info.makeAndModel} · ${info.state} (${info.reasons})'
        ' · $duplex',
      );
      setState(() => _printer = info);
      _maybeShowDuplexGuide();
    } catch (e) {
      if (!mounted) return;
      _log('Printer check failed: ${_friendly(e)}');
      setState(() {
        _printer = null;
        _printerError = _friendly(e);
      });
    } finally {
      if (mounted) setState(() => _checkingPrinter = false);
    }
  }

  /// Shows the manual two-pass duplex guide on launch when the printer
  /// reports that it cannot print on both sides automatically.
  void _maybeShowDuplexGuide() {
    if (_duplexGuideShown) return;
    final printer = _printer;
    if (printer == null || printer.supportsDuplex != false) return;
    _duplexGuideShown = true;
    // Wait for the current frame so the dialog opens over a built UI.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _openDuplexGuide();
    });
  }

  Future<void> _openDuplexGuide() {
    _duplexGuideShown = true;
    return showDuplexGuideDialog(
      context,
      supportsDuplex: _printer?.supportsDuplex,
    );
  }

  Future<void> _pickFile({bool append = false}) async {
    const group = XTypeGroup(
      label: 'PDF or photo',
      extensions: ['pdf', 'jpg', 'jpeg', 'png'],
      mimeTypes: ['application/pdf', 'image/jpeg', 'image/png'],
    );
    final picked = await openFiles(acceptedTypeGroups: const [group]);
    if (picked.isEmpty) return;

    await _openFiles([
      for (final file in picked) (file: File(file.path), name: file.name),
    ], append: append);
  }

  static const Set<String> _supportedExtensions = {'pdf', 'jpg', 'jpeg', 'png'};

  /// Opens every supported PDF/photo dropped onto the window.
  Future<void> _handleDrop(DropDoneDetails details) async {
    if (!mounted) return;
    setState(() => _draggingFile = false);
    if (_busy) return;

    final picked = <({File file, String name})>[];
    for (final item in details.files) {
      final rawName = item.name.isNotEmpty
          ? item.name
          : item.path.split(RegExp(r'[/\\]')).last;
      final name = rawName.isEmpty ? 'document' : rawName;
      final dot = name.lastIndexOf('.');
      final extension = dot >= 0 ? name.substring(dot + 1).toLowerCase() : '';
      if (!_supportedExtensions.contains(extension)) continue;

      _log('Dropped file: $name');
      var file = File(item.path);
      if (!file.existsSync()) {
        // Content URIs (Android) and file promises (macOS) have no readable
        // path; copy their bytes into a temporary file instead.
        try {
          final bytes = await item.readAsBytes();
          final tempDir = await Directory.systemTemp.createTemp(
            'myprinter_drop_',
          );
          file = File('${tempDir.path}${Platform.pathSeparator}$name');
          await file.writeAsBytes(bytes, flush: true);
        } catch (e) {
          _log('Could not read dropped file: $e');
          continue;
        }
      }
      picked.add((file: file, name: name));
    }

    if (picked.isNotEmpty) {
      await _openFiles(picked);
      return;
    }

    setState(() {
      _error = 'Only PDF, JPG and PNG files can be printed.';
      _success = null;
    });
  }

  /// Loads one file, replacing the current documents.
  Future<void> _openFile(File file, String name) =>
      _openFiles([(file: file, name: name)]);

  /// Loads [picked] files. With [append] they are added to the existing
  /// document list; otherwise they replace it.
  Future<void> _openFiles(
    List<({File file, String name})> picked, {
    bool append = false,
  }) async {
    final existing = <({File file, String name})>[];
    for (final item in picked) {
      if (!await item.file.exists()) {
        _log('File not found: ${item.file.path}');
        continue;
      }
      existing.add(item);
    }
    if (existing.isEmpty) {
      if (mounted) setState(() => _error = 'Could not open that file.');
      return;
    }
    if (!mounted) return;

    final syncSource = _syncAllSettings && _documents.isNotEmpty
        ? _documents[_activeDocumentIndex]
        : null;
    final inheritSettings = append
        ? _documents.isEmpty
        : _documents.length <= 1;
    final seedOptions = syncSource != null
        ? _optionsFor(syncSource)
        : inheritSettings
        ? _options
        : _options.copyWith(selection: PageSelection.all, pageRange: '');
    final added = <_Document>[];
    for (final item in existing) {
      _log('Selected file: ${item.name}');
      added.add(
        _Document(file: item.file, name: item.name, options: seedOptions),
      );
    }

    setState(() {
      if (!append) {
        for (final doc in _documents) {
          doc.dispose();
        }
        _documents.clear();
        _previewZoom = 1.0;
        _jobId = null;
      }
      _documents.addAll(added);
      if (_documents.length == 1) {
        final only = _documents.first;
        _options = only.options;
        _setRangeText(only.options.pageRange);
        _syncAllSettings = false;
      }
      _activeDocument ??= 0;
      _error = null;
      _success = null;
    });

    for (final doc in added) {
      try {
        final length = await doc.file.length();
        if (!mounted) return;
        _log('File size: ${_humanSize(length)}');
        setState(() => doc.size = length);
      } catch (_) {}
    }

    await _loadPreview();
  }

  void _removeDocument(_Document doc) {
    if (_busy) return;
    setState(() {
      final index = _documents.indexOf(doc);
      if (index >= 0) _documents.removeAt(index);
      doc.dispose();
      if (_documents.isEmpty) {
        _activeDocument = null;
        _jobId = null;
        _error = null;
        _success = null;
      } else {
        if (_activeDocument != null && _activeDocument! >= _documents.length) {
          _activeDocument = _documents.length - 1;
        }
        if (_documents.length <= 1) {
          _syncAllSettings = false;
        }
        if (_documents.length == 1) {
          final only = _documents.first;
          _options = only.options.copyWith(
            printerHost: _options.printerHost,
            printerPort: _options.printerPort,
            printerPath: _options.printerPath,
            secure: _options.secure,
          );
          only.options = _options;
          _setRangeText(only.options.pageRange);
        }
      }
    });
  }

  /// Lazily renders (and caches) one page for the vertical preview list.
  Future<Uint8List?> _previewFutureFor(_Document doc, int page) {
    return doc.previewFutures.putIfAbsent(
      page,
      () => _service.previewPage(
        input: doc.file,
        options: _optionsFor(doc),
        page: page,
      ),
    );
  }

  /// Loads preview metadata for documents that don't have a page count yet,
  /// or for every document when [reloadAll] is true (refresh / page numbers).
  Future<void> _loadPreview({bool reloadAll = false}) async {
    final docs = _documents
        .where((doc) => reloadAll || doc.pageCount == null)
        .toList();
    if (docs.isEmpty) return;
    setState(() {
      _busy = true;
      _stage = docs.length > 1
          ? 'Loading preview 1 of ${docs.length}...'
          : 'Loading preview...';
      _error = null;
    });
    try {
      for (var i = 0; i < docs.length; i++) {
        final doc = docs[i];
        if (docs.length > 1 && mounted) {
          setState(
            () => _stage = 'Loading preview ${i + 1} of ${docs.length}...',
          );
        }
        final previousCount = doc.pageCount;
        final suffix = _documents.length > 1 ? ' · ${doc.name}' : '';
        _log('Loading preview$suffix · ${_settingsSummary(_optionsFor(doc))}');
        try {
          final outcome = await _service.preview(
            input: doc.file,
            options: _optionsFor(doc),
          );
          if (!mounted) return;
          _log('Loaded ${outcome.pageCount} page(s)$suffix');
          setState(() {
            doc.previewFutures.clear();
            if (outcome.pngBytes != null) {
              doc.previewFutures[1] = Future<Uint8List?>.value(
                outcome.pngBytes,
              );
            }
            doc.pageCount = outcome.pageCount;
            doc.error = null;
            if (previousCount != outcome.pageCount) {
              doc.selectedPages
                ..clear()
                ..addAll(_pagesFor(doc));
            }
          });
        } catch (e) {
          if (!mounted) return;
          final message = _friendly(e);
          _log('Preview failed$suffix: $message');
          setState(() {
            doc.error = message;
            doc.pageCount = null;
            if (_documents.length == 1) _error = message;
          });
        }
      }
      if (mounted && _documentErrorMessage != null) {
        setState(() => _error = _documentErrorMessage);
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _stage = '';
        });
      }
    }
  }

  String? get _documentErrorMessage {
    if (_documents.isEmpty) return null;
    if (_documents.every((doc) => doc.error != null)) {
      return _documents.map((doc) => doc.error!).join('\n');
    }
    return null;
  }

  Future<void> _loadHistory() async {
    final records = await _historyStore.load(markInterrupted: true);
    if (!mounted) return;
    final currentIds = {for (final record in _history) record.id};
    final merged = <PrintJobRecord>[
      ...records.where((record) => !currentIds.contains(record.id)),
      ..._history,
    ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    setState(() => _history = merged.take(8).toList());
  }

  void _upsertRecord(PrintJobRecord record) {
    if (!mounted) return;
    setState(() {
      final index = _history.indexWhere((item) => item.id == record.id);
      if (index >= 0) {
        _history[index] = record;
      } else {
        _history.insert(0, record);
      }
      _history.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      if (_history.length > 8) {
        _history = _history.take(8).toList();
      }
    });
    unawaited(_historyStore.saveAll(_history));
  }

  void _removeRecord(PrintJobRecord record) {
    if (_busy) return;
    setState(() {
      _history.removeWhere((item) => item.id == record.id);
      if (_jobId == record.id) _jobId = null;
    });
    unawaited(_historyStore.saveAll(_history));
  }

  /// Reloads a failed/interrupted job with only its remaining pages selected.
  /// Every setting stays editable until the user presses Print.
  Future<void> _resumeRecord(PrintJobRecord record) async {
    if (_busy) return;
    final file = File(record.filePath);
    if (!await file.exists()) {
      _log('Cannot continue job: file not found at ${record.filePath}');
      if (mounted) {
        setState(
          () => _error =
              'Cannot continue this job because the original file is no '
              'longer available:\n${record.filePath}',
        );
      }
      return;
    }
    if (!mounted) return;

    final remaining = [...record.remainingPages]..sort();
    final options = record.options.copyWith(
      selection: PageSelection.custom,
      pageRange: PrintOptions.formatPageRange(remaining),
    );
    _log(
      'Continuing ${record.fileName} · ${remaining.length} of '
      '${record.totalPages} page(s) remaining',
    );
    final doc = _Document(file: file, name: record.fileName, options: options)
      ..selectedPages.addAll(remaining);
    setState(() {
      for (final old in _documents) {
        old.dispose();
      }
      _documents
        ..clear()
        ..add(doc);
      _activeDocument = 0;
      _previewZoom = 1.0;
      _syncAllSettings = false;
      _options = options;
      _setRangeText(options.pageRange);
      _jobId = record.id;
      _error = null;
      _success = null;
    });
    try {
      final length = await file.length();
      if (!mounted) return;
      setState(() => doc.size = length);
    } catch (_) {}
    await _loadPreview();
  }

  Future<void> _print() async {
    final printable = <_Document>[
      for (final doc in _documents)
        if (doc.pageCount != null && doc.selectedPages.isNotEmpty) doc,
    ];
    if (printable.isEmpty) return;
    final single = _documents.length == 1;
    final idBase = _jobId ?? '${DateTime.now().microsecondsSinceEpoch}';
    if (single) _jobId = idBase;

    setState(() {
      _busy = true;
      _error = null;
      _success = null;
      _stage = 'Starting...';
    });

    final jobTitle = single
        ? 'Printing ${printable.first.name}'
        : 'Printing ${printable.length} files';
    try {
      _log(
        'Print requested · $_totalSelectedPages page(s) selected · '
        '${_settingsSummary()}',
      );
      await PrintKeepAlive.start(
        title: jobTitle,
        text:
            'You can minimize the app or turn off the screen — '
            'printing continues in the background.',
      );

      var totalSent = 0;
      var filesDone = 0;
      final jobIds = <int>[];
      final allOrders = <String>[];
      String? lastSingleOrder;

      for (var i = 0; i < printable.length; i++) {
        final doc = printable[i];
        final id = single ? idBase : '$idBase-${i + 1}';
        PrintJobRecord? existing;
        if (single) {
          for (final record in _history) {
            if (record.id == id) {
              existing = record;
              break;
            }
          }
        }
        final docOptions = _optionsFor(doc);
        final initialOrder = docOptions.orderFor(doc.selectedPages);
        // Continuing the same remaining pages keeps the pages accepted earlier
        // in the totals.
        final samePages =
            existing != null &&
            initialOrder.length == existing.remainingPages.length &&
            initialOrder.toSet().containsAll(existing.remainingPages);
        final priorSent = samePages ? existing.sentPages : 0;
        final total = priorSent + initialOrder.length;
        final createdAt = existing?.createdAt ?? DateTime.now();
        var sentPages = priorSent;
        var remainingPages = List<int>.from(initialOrder);

        PrintJobRecord buildRecord(PrintJobStatus status, {String? error}) =>
            PrintJobRecord(
              id: id,
              filePath: doc.file.path,
              fileName: doc.name,
              createdAt: createdAt,
              updatedAt: DateTime.now(),
              options: docOptions,
              totalPages: total,
              sentPages: sentPages,
              remainingPages: List<int>.from(remainingPages),
              status: status,
              error: error,
            );

        _upsertRecord(buildRecord(PrintJobStatus.printing));
        final suffix = single ? '' : ' · ${doc.name}';
        _log(
          'Print requested · ${initialOrder.length} page(s) selected$suffix · '
          '${_settingsSummary(docOptions)}',
        );
        try {
          var lastStage = '';
          final outcome = await _service.print(
            input: doc.file,
            options: docOptions,
            pages: doc.selectedPages,
            onStage: (stage) {
              final shown = single ? stage : '${doc.name}: $stage';
              if (shown != lastStage) {
                lastStage = shown;
                _log(shown);
              }
              if (mounted) setState(() => _stage = shown);
            },
            onProgress: (sent, remaining) async {
              sentPages = priorSent + sent;
              remainingPages = List<int>.from(remaining);
              _upsertRecord(buildRecord(PrintJobStatus.printing));
            },
          );
          if (!mounted) return;
          sentPages = priorSent + outcome.pageCount;
          remainingPages = <int>[];
          _upsertRecord(buildRecord(PrintJobStatus.completed));

          totalSent += outcome.pageCount;
          filesDone++;
          final ids = [
            for (final response in outcome.responses)
              if (response.integer('job-id') != null)
                response.integer('job-id')!,
          ];
          jobIds.addAll(ids);
          final order = outcome.order.join(', ');
          lastSingleOrder = order;
          allOrders.add(
            single ? order : '${doc.name}: ${outcome.order.join(', ')}',
          );
          final jobsLabel = ids.isEmpty
              ? ''
              : ids.length == 1
              ? ' · job #${ids.first}'
              : ' · jobs ${ids.map((id) => '#$id').join(', ')}';
          _log(
            'Job${ids.length > 1 ? 's' : ''} sent$jobsLabel$suffix · '
            '${outcome.pageCount} page(s) · '
            '${outcome.order.isEmpty ? '' : 'order ${outcome.order.first}..${outcome.order.last}'}',
          );
        } catch (e) {
          if (!mounted) return;
          final raw = _friendly(e);
          final message = single ? raw : '${doc.name}: $raw';
          _log('Print failed: $message');
          _upsertRecord(buildRecord(PrintJobStatus.failed, error: message));
          setState(() => _error = message);
          return;
        }
      }

      if (!mounted) return;
      _jobId = null;
      final jobsLabel = jobIds.isEmpty
          ? ''
          : jobIds.length == 1
          ? ' · job #${jobIds.first}'
          : ' · jobs ${jobIds.map((id) => '#$id').join(', ')}';
      setState(() {
        _success = single
            ? 'Sent $totalSent page(s)$jobsLabel.\n'
                  'Page order: ${lastSingleOrder ?? ''}'
            : 'Sent $totalSent page(s) from $filesDone file(s)$jobsLabel.\n'
                  'Files: ${allOrders.join(' · ')}';
      });
      await _probe();
    } finally {
      await PrintKeepAlive.stop();
      if (mounted) {
        setState(() {
          _busy = false;
          _stage = '';
        });
      }
    }
  }

  /// Effective options for one document, including its own full settings,
  /// with the shared printer connection merged in.
  PrintOptions _optionsFor(_Document doc) {
    final base = _documents.length <= 1 ? _options : doc.options;
    return base.copyWith(
      printerHost: _options.printerHost,
      printerPort: _options.printerPort,
      printerPath: _options.printerPath,
      secure: _options.secure,
    );
  }

  /// Pages selected from the document's own filter/range.
  Set<int> _pagesFor(_Document doc) {
    final count = doc.pageCount;
    if (count == null) return <int>{};
    return _optionsFor(doc).filterPages(count).toSet();
  }

  void _update(PrintOptions next) {
    final filtersChanged =
        next.selection != _options.selection ||
        next.pageRange != _options.pageRange;
    setState(() {
      _options = next;
      if (_documents.length <= 1) {
        // Single document (or no document yet): the global settings apply to
        // it and stay mirrored in the document.
        for (final doc in _documents) {
          doc.options = next;
          _setDocRangeText(doc, next.pageRange);
          if (filtersChanged && doc.pageCount != null) {
            doc.selectedPages
              ..clear()
              ..addAll(next.filterPages(doc.pageCount!));
          }
        }
      }
    });
  }

  /// Applies shared settings to every document in the queue. Page selections
  /// are recalculated per file when the page filter/range changes (or when
  /// [forceSelections] is set, e.g. when turning the sync toggle on).
  void _applySharedOptions(
    PrintOptions shared, {
    bool forceSelections = false,
  }) {
    final sharedBlankCustom =
        shared.selection == PageSelection.custom &&
        shared.pageRange.trim().isEmpty;
    for (final d in _documents) {
      final filtersChanged =
          forceSelections ||
          shared.selection != d.options.selection ||
          shared.pageRange != d.options.pageRange;
      d.options = shared;
      _setDocRangeText(d, shared.pageRange);
      d.previewFutures.clear();
      if (filtersChanged && d.pageCount != null) {
        d.selectedPages.clear();
        if (!sharedBlankCustom) {
          d.selectedPages.addAll(shared.filterPages(d.pageCount!));
        }
      }
    }
  }

  void _setSyncAllSettings(bool enabled) {
    if (_busy) return;
    final source = _documents.isEmpty ? null : _documents[_activeDocumentIndex];
    setState(() {
      _syncAllSettings = enabled;
      if (enabled && _documents.length > 1 && source != null) {
        // Turning sync on copies the selected file's settings to every file
        // and replaces per-file page selections using the shared filter/range.
        final shared = _optionsFor(source);
        final sourcePages = {...source.selectedPages};
        final sharedBlankCustom =
            shared.selection == PageSelection.custom &&
            shared.pageRange.trim().isEmpty;
        for (final d in _documents) {
          d.options = shared;
          _setDocRangeText(d, shared.pageRange);
          d.previewFutures.clear();
          final count = d.pageCount;
          if (count == null) continue;
          d.selectedPages.clear();
          if (sharedBlankCustom) {
            // A blank custom range after Clear means "nothing selected";
            // otherwise blank custom means all pages.
            if (sourcePages.isNotEmpty) {
              d.selectedPages.addAll(shared.filterPages(count));
            }
          } else {
            d.selectedPages.addAll(shared.filterPages(count));
          }
        }
      }
    });
  }

  /// Updates one file's full settings when several files are loaded.
  void _updateFor(_Document doc, PrintOptions next) {
    if (_documents.length <= 1) {
      _update(next);
      return;
    }
    if (_syncAllSettings) {
      setState(() => _applySharedOptions(next));
      return;
    }
    final filtersChanged =
        next.selection != doc.options.selection ||
        next.pageRange != doc.options.pageRange;
    setState(() {
      doc.options = next;
      _setDocRangeText(doc, next.pageRange);
      doc.previewFutures.clear();
      if (filtersChanged && doc.pageCount != null) {
        doc.selectedPages
          ..clear()
          ..addAll(_optionsFor(doc).filterPages(doc.pageCount!));
      }
    });
  }

  void _setRangeText(String text) {
    if (_rangeController.text == text) return;
    _rangeController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _setDocRangeText(_Document doc, String text) {
    if (doc.rangeController.text == text) return;
    doc.rangeController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  /// Manual tick/un-tick switches that document to "Custom page range" and
  /// mirrors the ticks in its range field. Single-document mode also mirrors
  /// it into the shared Settings options. With sync enabled the same page
  /// selection is applied to every file (valid pages only).
  void _applyManualSelection(VoidCallback change, {_Document? doc}) {
    final target = doc ?? (_documents.isEmpty ? null : _documents.first);
    setState(() {
      change();
      if (target == null) return;
      final range = PrintOptions.formatPageRange(target.selectedPages);
      if (_syncAllSettings && _documents.length > 1) {
        final sharedPages = {...target.selectedPages};
        for (final d in _documents) {
          d.options = d.options.copyWith(
            selection: PageSelection.custom,
            pageRange: range,
          );
          _setDocRangeText(d, range);
          final count = d.pageCount;
          d.selectedPages
            ..clear()
            ..addAll(
              count == null
                  ? const <int>{}
                  : sharedPages.where((p) => p >= 1 && p <= count),
            );
        }
        return;
      }
      target.options = target.options.copyWith(
        selection: PageSelection.custom,
        pageRange: range,
      );
      _setDocRangeText(target, range);
      if (_documents.length == 1) {
        _options = _options.withManualPages(target.selectedPages);
        _setRangeText(_options.pageRange);
      }
    });
  }

  void _selectAllFor(_Document doc) {
    if (_syncAllSettings && _documents.length > 1) {
      setState(() {
        for (final d in _documents) {
          d.options = d.options.copyWith(
            selection: PageSelection.all,
            pageRange: '',
          );
          _setDocRangeText(d, '');
          final count = d.pageCount;
          d.selectedPages
            ..clear()
            ..addAll(
              count == null
                  ? const <int>{}
                  : List<int>.generate(count, (i) => i + 1),
            );
        }
      });
      return;
    }
    _applyManualSelection(() {
      doc.selectedPages.addAll(
        List<int>.generate(doc.pageCount ?? 0, (i) => i + 1),
      );
    }, doc: doc);
  }

  void _clearFor(_Document doc) {
    if (_syncAllSettings && _documents.length > 1) {
      setState(() {
        for (final d in _documents) {
          d.selectedPages.clear();
          d.options = d.options.copyWith(
            selection: PageSelection.custom,
            pageRange: '',
          );
          _setDocRangeText(d, '');
        }
      });
      return;
    }
    _applyManualSelection(doc.selectedPages.clear, doc: doc);
  }

  void _setDocSelection(_Document doc, PageSelection selection) {
    if (_documents.length <= 1) {
      _setRangeText('');
      _update(_options.copyWith(selection: selection, pageRange: ''));
      return;
    }
    if (_syncAllSettings) {
      setState(() {
        for (final d in _documents) {
          d.options = d.options.copyWith(selection: selection, pageRange: '');
          _setDocRangeText(d, '');
          final count = d.pageCount;
          if (count == null) continue;
          d.selectedPages
            ..clear()
            ..addAll(d.options.filterPages(count));
        }
      });
      return;
    }
    setState(() {
      doc.options = doc.options.copyWith(selection: selection, pageRange: '');
      _setDocRangeText(doc, '');
      if (doc.pageCount == null) return;
      doc.selectedPages
        ..clear()
        ..addAll(_pagesFor(doc));
    });
  }

  void _setDocRange(_Document doc, String value) {
    if (_documents.length <= 1) {
      _update(
        _options.copyWith(selection: PageSelection.custom, pageRange: value),
      );
      return;
    }
    if (_syncAllSettings) {
      setState(() {
        for (final d in _documents) {
          d.options = d.options.copyWith(
            selection: PageSelection.custom,
            pageRange: value,
          );
          _setDocRangeText(d, value);
          final count = d.pageCount;
          if (count == null) continue;
          d.selectedPages
            ..clear()
            ..addAll(d.options.filterPages(count));
        }
      });
      return;
    }
    setState(() {
      doc.options = doc.options.copyWith(
        selection: PageSelection.custom,
        pageRange: value,
      );
      if (doc.pageCount == null) return;
      doc.selectedPages
        ..clear()
        ..addAll(_pagesFor(doc));
    });
  }

  List<int> _orderedSelection(_Document doc) =>
      _options.orderFor(doc.selectedPages);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _buildHeader(context, scheme),
            _buildTabBar(scheme),
            Expanded(
              child: TabBarView(
                controller: _tabs,
                children: [
                  _buildPrintTab(context, scheme),
                  _buildPreviewTab(context, scheme),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTabBar(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 10),
      child: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 460),
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(14),
          ),
          child: TabBar(
            controller: _tabs,
            dividerHeight: 0,
            indicatorSize: TabBarIndicatorSize.tab,
            indicator: BoxDecoration(
              color: scheme.primary,
              borderRadius: BorderRadius.circular(10),
            ),
            labelColor: scheme.onPrimary,
            unselectedLabelColor: scheme.onSurfaceVariant,
            labelStyle: const TextStyle(fontWeight: FontWeight.w600),
            tabs: const [
              Tab(height: 40, text: 'Print'),
              Tab(height: 40, text: 'PDF preview'),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPrintTab(BuildContext context, ColorScheme scheme) {
    final compact = _isCompact(context);
    final horizontalPadding = compact ? 0.0 : 24.0;
    return DropTarget(
      enable: !_busy,
      onDragEntered: (_) {
        if (!_draggingFile) setState(() => _draggingFile = true);
      },
      onDragExited: (_) {
        if (_draggingFile) setState(() => _draggingFile = false);
      },
      onDragDone: _handleDrop,
      child: Stack(
        children: [
          Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(
                    horizontalPadding,
                    8,
                    horizontalPadding,
                    24,
                  ),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1240),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildFileCard(context, scheme),
                          const SizedBox(height: 16),
                          _buildSettingsCard(context, scheme),
                          const SizedBox(height: 16),
                          _buildOrderCard(context, scheme),
                          if (_history.isNotEmpty) ...[
                            const SizedBox(height: 16),
                            _buildHistoryCard(context, scheme),
                          ],
                          const SizedBox(height: 16),
                          _buildPrinterCard(context, scheme),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              _buildPrintBar(context, scheme),
            ],
          ),
          if (_draggingFile)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  color: scheme.primary.withValues(alpha: 0.14),
                  alignment: Alignment.center,
                  child: Container(
                    margin: const EdgeInsets.all(24),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 28,
                      vertical: 22,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.surface,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: scheme.primary, width: 2),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.16),
                          blurRadius: 18,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.file_download_outlined,
                          size: 40,
                          color: scheme.primary,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'Drop to open',
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: scheme.primary,
                              ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'PDF · JPG · PNG',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context, ColorScheme scheme) {
    final printer = _printer;
    final online = printer != null;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final brand = Row(
      children: [
        Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [scheme.primary, scheme.tertiary],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Icon(Icons.print_rounded, color: scheme.onPrimary),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Universal Printer Application',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                ),
              ),
              Text(
                'Direct IPP printing · no server',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ],
    );
    final themeButton = IconButton(
      onPressed: widget.onToggleTheme,
      tooltip: isDark ? 'Switch to light mode' : 'Switch to dark mode',
      color: scheme.onSurface,
      icon: Icon(isDark ? Icons.light_mode_rounded : Icons.dark_mode_rounded),
    );
    final printerChip = _PrinterChip(
      online: online,
      checking: _checkingPrinter,
      label: online
          ? '${printer.makeAndModel} · ${printer.state}'
          : (_printerError != null ? 'Printer offline' : 'Checking...'),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        // Keep the theme toggle reachable on narrow phone screens instead of
        // letting the brand row push it off the right edge.
        final compact = constraints.maxWidth < _compactBreakpoint;
        if (compact) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                brand,
                const SizedBox(height: 8),
                Row(
                  children: [
                    themeButton,
                    const SizedBox(width: 4),
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: printerChip,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
          child: Row(
            children: [
              Expanded(child: brand),
              const SizedBox(width: 12),
              themeButton,
              const SizedBox(width: 4),
              Flexible(
                flex: 0,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 360),
                  child: printerChip,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildFileCard(BuildContext context, ColorScheme scheme) {
    final docs = _documents;
    final hasFile = docs.isNotEmpty;
    return _SectionCard(
      icon: Icons.description_outlined,
      title: 'Document',
      trailing: hasFile
          ? TextButton.icon(
              onPressed: _busy ? null : _pickFile,
              icon: const Icon(Icons.swap_horiz, size: 18),
              label: const Text('Change'),
            )
          : null,
      child: !hasFile
          ? InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: _busy ? null : _pickFile,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  vertical: 36,
                  horizontal: 20,
                ),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.04),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: scheme.primary.withValues(alpha: 0.35),
                    width: 1.4,
                  ),
                ),
                child: Column(
                  children: [
                    Icon(
                      Icons.upload_file_rounded,
                      size: 42,
                      color: scheme.primary,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Choose PDFs or photos',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'PDF · JPG · PNG · select or drop one or more files here',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.tonalIcon(
                      onPressed: _busy ? null : _pickFile,
                      icon: const Icon(Icons.folder_open_rounded),
                      label: const Text('Browse files'),
                    ),
                  ],
                ),
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (docs.length > 1) ...[
                  Text(
                    '${docs.length} files · $_totalPages pages total',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                for (var i = 0; i < docs.length; i++) ...[
                  if (i > 0) const Divider(height: 20),
                  _buildDocumentRow(context, scheme, docs[i]),
                ],
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _busy ? null : () => _pickFile(append: true),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Add files'),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildDocumentRow(
    BuildContext context,
    ColorScheme scheme,
    _Document doc,
  ) {
    final single = _documents.length == 1;
    final meta = <String>[
      if (doc.pageCount != null) '${doc.pageCount} pages',
      if (doc.size != null) _humanSize(doc.size!),
      if (doc.pageCount == null && doc.error == null && _busy)
        'Loading pages...',
    ].join(' · ');
    final subtitle = doc.error != null && doc.pageCount == null
        ? doc.error!
        : meta;
    final row = Row(
      children: [
        Container(
          width: single ? 64 : 48,
          height: single ? 64 : 48,
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Icon(
            Icons.insert_drive_file_rounded,
            color: scheme.primary,
            size: single ? 30 : 24,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                doc.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(
                  context,
                ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: doc.error != null && doc.pageCount == null
                      ? scheme.error
                      : scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        if (single)
          IconButton(
            tooltip: 'Refresh preview',
            onPressed: _busy ? null : () => _loadPreview(reloadAll: true),
            icon: const Icon(Icons.refresh_rounded),
          )
        else
          IconButton(
            tooltip: 'Remove ${doc.name}',
            onPressed: _busy ? null : () => _removeDocument(doc),
            icon: const Icon(Icons.close_rounded),
          ),
      ],
    );
    if (single) return row;

    // Selecting a file in the Document card also selects it for the
    // per-file Settings and Pages to print panel.
    final index = _documents.indexOf(doc);
    final selected = index == _activeDocumentIndex;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: ValueKey('document-row-${doc.name}'),
        borderRadius: BorderRadius.circular(12),
        onTap: _busy ? null : () => _selectActiveDocument(index),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          decoration: BoxDecoration(
            color: selected
                ? scheme.primary.withValues(alpha: 0.07)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
          ),
          child: row,
        ),
      ),
    );
  }

  Widget _buildPagesSection(
    BuildContext context,
    ColorScheme scheme,
    _Document doc,
  ) {
    final total = doc.pageCount;
    if (total == null) return const SizedBox.shrink();
    final tiles = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (var page = 1; page <= total; page++)
          _pageTile(context, scheme, doc, page),
      ],
    );
    final grid = Scrollbar(
      child: SingleChildScrollView(
        key: ValueKey('pages-grid-scroll-${doc.name}'),
        child: tiles,
      ),
    );
    return _SectionCard(
      embedded: true,
      collapsible: true,
      icon: Icons.checklist_rounded,
      title: 'Pages to print',
      trailing: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: scheme.primary.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          '${doc.selectedPages.length} of $total',
          style: TextStyle(
            color: scheme.primary,
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final actions = Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              TextButton(
                key: ValueKey('doc-select-all-${doc.name}'),
                onPressed: _busy ? null : () => _selectAllFor(doc),
                child: const Text('Select all'),
              ),
              TextButton(
                key: ValueKey('doc-clear-${doc.name}'),
                onPressed: _busy ? null : () => _clearFor(doc),
                child: const Text('Clear'),
              ),
            ],
          );
          // When the card has a bounded height, the grid takes all remaining
          // height and scrolls inside itself. During intrinsic measurement
          // (unbounded height) it falls back to a fixed maximum so the card
          // can report a natural height.
          if (constraints.hasBoundedHeight) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                actions,
                const SizedBox(height: 8),
                Expanded(
                  child: Container(
                    key: ValueKey('pages-grid-${doc.name}'),
                    alignment: Alignment.topLeft,
                    child: grid,
                  ),
                ),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              actions,
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: Container(
                  key: ValueKey('pages-grid-${doc.name}'),
                  alignment: Alignment.topLeft,
                  child: grid,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _pageTile(
    BuildContext context,
    ColorScheme scheme,
    _Document doc,
    int page,
  ) {
    final selected = doc.selectedPages.contains(page);
    return MouseRegion(
      cursor: _busy ? SystemMouseCursors.basic : SystemMouseCursors.click,
      child: GestureDetector(
        onTap: _busy
            ? null
            : () => _applyManualSelection(() {
                if (selected) {
                  doc.selectedPages.remove(page);
                } else {
                  doc.selectedPages.add(page);
                }
              }, doc: doc),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: 46,
          height: 38,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? scheme.primary : scheme.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? scheme.primary : scheme.outlineVariant,
            ),
          ),
          child: Text(
            '$page',
            style: TextStyle(
              color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPreviewTab(BuildContext context, ColorScheme scheme) {
    final compact = _isCompact(context);
    final horizontalPadding = compact ? 0.0 : 24.0;
    if (_documents.isEmpty) {
      return Padding(
        padding: EdgeInsets.fromLTRB(
          horizontalPadding,
          8,
          horizontalPadding,
          24,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.picture_as_pdf_outlined,
                  size: 56,
                  color: scheme.primary,
                ),
                const SizedBox(height: 14),
                Text(
                  'Choose a document to preview',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'PDF, JPG and PNG files can be previewed page by page '
                  'before printing.',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 18),
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : _pickFile,
                  icon: const Icon(Icons.folder_open_rounded),
                  label: const Text('Browse files'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final docs = _documents;
    final single = docs.length == 1;
    final active = docs[_activeDocumentIndex];
    final anyMissing = docs.any((doc) => doc.pageCount == null);
    final totalSize = docs.fold<int>(0, (sum, doc) => sum + (doc.size ?? 0));
    final meta = single
        ? [
            if (docs.first.pageCount != null) '${docs.first.pageCount} pages',
            if (docs.first.size != null) _humanSize(docs.first.size!),
          ].join(' · ')
        : [
            if (active.pageCount != null)
              '${active.name} · ${active.pageCount} pages',
            if (!anyMissing) '$_totalPages pages total',
            if (totalSize > 0) _humanSize(totalSize),
          ].join(' · ');

    return Padding(
      padding: EdgeInsets.fromLTRB(horizontalPadding, 8, horizontalPadding, 24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1240),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 46,
                    height: 46,
                    decoration: BoxDecoration(
                      color: scheme.primary.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      single
                          ? Icons.insert_drive_file_rounded
                          : Icons.folder_copy_rounded,
                      color: scheme.primary,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          single ? docs.first.name : '${docs.length} files',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall
                              ?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          meta,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _pickFile,
                    icon: const Icon(Icons.swap_horiz, size: 18),
                    label: const Text('Change'),
                  ),
                ],
              ),
              if (!single) ...[
                const SizedBox(height: 10),
                _buildPreviewFileSelector(context, scheme),
              ],
              const SizedBox(height: 12),
              _buildPreviewToolbar(context, scheme),
              const SizedBox(height: 12),
              Expanded(child: _buildPreviewList(context, scheme)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPreviewFileSelector(BuildContext context, ColorScheme scheme) {
    final index = _activeDocumentIndex;
    return SizedBox(
      height: 42,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _documents.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final doc = _documents[i];
          return ChoiceChip(
            key: ValueKey('preview-file-${doc.name}'),
            label: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 200),
              child: Text(
                doc.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            selected: i == index,
            onSelected: _busy ? null : (_) => _selectActiveDocument(i),
          );
        },
      ),
    );
  }

  void _setPreviewZoom(double zoom) {
    final next = zoom.clamp(_minPreviewZoom, _maxPreviewZoom).toDouble();
    if (next == _previewZoom) return;
    setState(() => _previewZoom = next);
  }

  Widget _buildPreviewToolbar(BuildContext context, ColorScheme scheme) {
    final single = _documents.length == 1;
    final active = _documents[_activeDocumentIndex];
    final total = active.pageCount;
    final label = total == null
        ? 'Loading pages...'
        : single
        ? '$total page(s) · scroll vertically'
        : '${active.name} · $total page(s) · scroll vertically';
    return Wrap(
      spacing: 10,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.view_agenda_outlined, size: 18, color: scheme.primary),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: 'Zoom out',
              onPressed: _previewZoom > _minPreviewZoom
                  ? () => _setPreviewZoom(_previewZoom - _previewZoomStep)
                  : null,
              icon: const Icon(Icons.zoom_out_rounded),
            ),
            Container(
              constraints: const BoxConstraints(minWidth: 52),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '${(_previewZoom * 100).round()}%',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: scheme.primary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            IconButton(
              tooltip: 'Zoom in',
              onPressed: _previewZoom < _maxPreviewZoom
                  ? () => _setPreviewZoom(_previewZoom + _previewZoomStep)
                  : null,
              icon: const Icon(Icons.zoom_in_rounded),
            ),
            IconButton(
              tooltip: 'Reset zoom',
              onPressed: _previewZoom != 1.0
                  ? () => _setPreviewZoom(1.0)
                  : null,
              icon: const Icon(Icons.fit_screen_rounded),
            ),
          ],
        ),
        TextButton.icon(
          onPressed: _busy ? null : () => _loadPreview(reloadAll: true),
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Refresh'),
        ),
        FilledButton.tonalIcon(
          onPressed: () => _tabs.animateTo(0),
          icon: const Icon(Icons.tune_rounded, size: 18),
          label: const Text('Print settings'),
        ),
      ],
    );
  }

  Widget _buildPreviewList(BuildContext context, ColorScheme scheme) {
    final active = _documents[_activeDocumentIndex];
    final count = active.pageCount;
    final entries = <({_Document doc, int page})>[
      if (count != null)
        for (var page = 1; page <= count; page++) (doc: active, page: page),
    ];
    if (entries.isEmpty) {
      if (count == 0) {
        return Center(
          child: Text(
            'This document has no pages.',
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
        );
      }
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_busy && count == null)
              const CircularProgressIndicator(strokeWidth: 2.5)
            else
              Icon(
                Icons.picture_as_pdf_outlined,
                size: 42,
                color: scheme.outline,
              ),
            const SizedBox(height: 12),
            Text(
              _busy && count == null
                  ? 'Loading pages...'
                  : active.error ?? 'Preview is not available.',
              textAlign: TextAlign.center,
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportWidth = constraints.maxWidth;
        const maxBaseWidth = 820.0;
        final baseWidth = viewportWidth < maxBaseWidth
            ? (viewportWidth - 14).clamp(120.0, maxBaseWidth).toDouble()
            : maxBaseWidth;
        final pageWidth = baseWidth * _previewZoom;
        final contentWidth = pageWidth + 14 > viewportWidth
            ? pageWidth + 14
            : viewportWidth;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: contentWidth,
            height: constraints.maxHeight,
            child: Scrollbar(
              controller: _previewScrollController,
              thumbVisibility: true,
              child: ListView.separated(
                controller: _previewScrollController,
                padding: const EdgeInsets.fromLTRB(2, 2, 12, 12),
                itemCount: entries.length,
                separatorBuilder: (_, _) => const SizedBox(height: 18),
                itemBuilder: (context, index) => _buildPreviewPage(
                  context,
                  scheme,
                  entries[index].doc,
                  entries[index].page,
                  pageWidth,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildPreviewPage(
    BuildContext context,
    ColorScheme scheme,
    _Document doc,
    int page,
    double pageWidth,
  ) {
    final single = _documents.length == 1;
    final selected = doc.selectedPages.contains(page);
    return Center(
      child: SizedBox(
        width: pageWidth,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      single ? 'Page $page' : '${doc.name} · Page $page',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      selected
                          ? 'Selected for printing'
                          : 'Not selected for printing',
                      textAlign: TextAlign.end,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: selected ? scheme.primary : scheme.error,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: scheme.outlineVariant),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.06),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: FutureBuilder<Uint8List?>(
                future: _previewFutureFor(doc, page),
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const SizedBox(
                      height: 320,
                      child: Center(
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      ),
                    );
                  }
                  final bytes = snapshot.data;
                  final error = snapshot.error;
                  if (bytes == null || error != null) {
                    return SizedBox(
                      height: 260,
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.broken_image_outlined,
                                size: 34,
                                color: scheme.error,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                single
                                    ? 'Could not render page $page.'
                                    : 'Could not render ${doc.name} page $page.',
                                style: Theme.of(context).textTheme.bodyMedium
                                    ?.copyWith(color: scheme.error),
                              ),
                              if (error != null) ...[
                                const SizedBox(height: 4),
                                Text(
                                  _friendly(error),
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                  style: Theme.of(context).textTheme.bodySmall
                                      ?.copyWith(
                                        color: scheme.onSurfaceVariant,
                                      ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    );
                  }
                  return Image.memory(
                    bytes,
                    width: double.infinity,
                    fit: BoxFit.fitWidth,
                    gaplessPlayback: true,
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOrderCard(BuildContext context, ColorScheme scheme) {
    final docs = _documents
        .where((doc) => doc.pageCount != null)
        .toList(growable: false);
    Widget body;
    if (docs.isEmpty) {
      body = Text(
        'Select a document to see the print order.',
        style: Theme.of(
          context,
        ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
      );
    } else if (_documents.length == 1) {
      body = _buildOrderSummary(context, scheme, docs.first);
    } else {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < docs.length; i++) ...[
            if (i > 0) const SizedBox(height: 12),
            Text(
              docs[i].name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(
                context,
              ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            _buildOrderSummary(
              context,
              scheme,
              docs[i],
              showReverseHint: false,
            ),
          ],
          if (_options.reverse) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(Icons.swap_vert_rounded, size: 16, color: scheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Reversed for the face-up tray, so the stack comes out in reading order.',
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: scheme.primary),
                  ),
                ),
              ],
            ),
          ],
        ],
      );
    }
    return _SectionCard(
      collapsible: true,
      icon: Icons.format_list_numbered_rounded,
      title: 'Print order',
      child: body,
    );
  }

  Widget _buildOrderSummary(
    BuildContext context,
    ColorScheme scheme,
    _Document doc, {
    bool showReverseHint = true,
  }) {
    final order = _orderedSelection(doc);
    final shown = order.length <= 16
        ? order.join('  →  ')
        : '${order.take(12).join('  →  ')}  →  …  →  ${order.last}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          order.isEmpty
              ? 'No pages selected'
              : '${order.length} page(s) will be sent in this order:',
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            if (order.isEmpty)
              Chip(
                label: const Text('Empty selection'),
                backgroundColor: scheme.errorContainer,
              )
            else
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: scheme.primary.withValues(alpha: 0.2),
                  ),
                ),
                child: Text(
                  shown,
                  style: const TextStyle(
                    fontFeatures: [FontFeature.tabularFigures()],
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
          ],
        ),
        if (showReverseHint && _options.reverse) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(Icons.swap_vert_rounded, size: 16, color: scheme.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Reversed for the face-up tray, so the stack comes out in reading order.',
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: scheme.primary),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildHistoryCard(BuildContext context, ColorScheme scheme) {
    return _SectionCard(
      icon: Icons.history_rounded,
      title: 'Print history',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Failed or interrupted jobs keep their remaining pages. '
            'Continue loads them with the saved settings, all editable.',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < _history.length; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            _buildHistoryEntry(context, scheme, _history[i]),
          ],
        ],
      ),
    );
  }

  Widget _buildHistoryEntry(
    BuildContext context,
    ColorScheme scheme,
    PrintJobRecord record,
  ) {
    final statusLabel = switch (record.status) {
      PrintJobStatus.printing => 'Printing',
      PrintJobStatus.interrupted => 'Interrupted',
      PrintJobStatus.failed => 'Failed',
      PrintJobStatus.completed => 'Completed',
    };
    final statusColor = switch (record.status) {
      PrintJobStatus.completed => const Color(0xFF15803D),
      PrintJobStatus.printing => scheme.primary,
      PrintJobStatus.failed => scheme.error,
      PrintJobStatus.interrupted => const Color(0xFFB45309),
    };
    final remaining = record.remainingPages.length;
    final progress = record.status == PrintJobStatus.completed
        ? '${record.totalPages} of ${record.totalPages} page(s) sent'
        : '${record.sentPages} of ${record.totalPages} page(s) sent · '
              '$remaining remaining';
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  record.fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(
                    context,
                  ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  statusLabel,
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            progress,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
          if (record.error != null && record.error!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              record.error!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ],
          Row(
            children: [
              Expanded(
                child: Text(
                  _formatHistoryTime(record.updatedAt),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (record.canResume)
                TextButton.icon(
                  onPressed: _busy ? null : () => _resumeRecord(record),
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  label: const Text('Continue'),
                ),
              IconButton(
                onPressed: _busy ? null : () => _removeRecord(record),
                icon: const Icon(Icons.delete_outline_rounded, size: 20),
                tooltip: 'Remove from history',
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _formatHistoryTime(DateTime time) {
    final local = time.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(local.day)}/${two(local.month)} ${two(local.hour)}:'
        '${two(local.minute)}';
  }

  Widget _buildPrinterCard(BuildContext context, ColorScheme scheme) {
    final printer = _printer;
    final error = _printerError;
    final online = _onlinePalette(scheme);
    return _SectionCard(
      collapsible: true,
      icon: Icons.print_outlined,
      title: 'Printer',
      trailing: TextButton.icon(
        onPressed: _checkingPrinter ? null : _probe,
        icon: _checkingPrinter
            ? const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.wifi_tethering_rounded, size: 18),
        label: const Text('Test'),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _hostController,
            decoration: const InputDecoration(
              labelText: 'Printer IP address',
              prefixIcon: Icon(Icons.lan_outlined),
            ),
            onChanged: (value) {
              _update(_options.copyWith(printerHost: value.trim()));
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            value: _options.secure,
            onChanged: _busy
                ? null
                : (value) {
                    _update(_options.copyWith(secure: value));
                    _probe();
                  },
            title: const Text('Secure connection (IPPS/TLS)'),
            subtitle: Text(
              'Keep on for this printer. Turn off only if it has no HTTPS support.',
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
            ),
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: printer != null
                  ? online.background
                  : (error != null
                        ? scheme.errorContainer.withValues(alpha: 0.5)
                        : scheme.surfaceContainerHighest),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Icon(
                  printer != null
                      ? Icons.check_circle_rounded
                      : (error != null
                            ? Icons.error_outline_rounded
                            : Icons.hourglass_bottom_rounded),
                  size: 18,
                  color: printer != null
                      ? online.foreground
                      : (error != null ? scheme.error : scheme.outline),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    printer != null
                        ? '${printer.makeAndModel} — ${printer.state}'
                        : (error ?? 'Checking printer...'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: printer != null
                          ? online.foreground
                          : (error != null
                                ? scheme.error
                                : scheme.onSurfaceVariant),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                if (error != null)
                  IconButton(
                    onPressed: _copyError,
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    color: scheme.error,
                    tooltip: 'Copy error and logs',
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                  ),
              ],
            ),
          ),
          if (printer != null) ...[
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  switch (printer.supportsDuplex) {
                    true => Icons.content_copy_rounded,
                    false => Icons.flip_rounded,
                    null => Icons.help_outline_rounded,
                  },
                  size: 15,
                  color: printer.supportsDuplex == false
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    switch (printer.supportsDuplex) {
                      true => 'Automatic duplex: supported',
                      false =>
                        'Automatic duplex: not supported · two-pass printing '
                            'needed for both sides',
                      null => 'Automatic duplex: not reported by the printer',
                    },
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: printer.supportsDuplex == false
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                if (printer.supportsDuplex == false)
                  TextButton(
                    onPressed: _busy ? null : _openDuplexGuide,
                    child: const Text('Guide'),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          Text(
            'Talks directly to ${_options.printerUri}',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  int get _activeDocumentIndex {
    if (_documents.isEmpty) return 0;
    final index = _activeDocument ?? 0;
    if (index < 0) return 0;
    if (index >= _documents.length) return _documents.length - 1;
    return index;
  }

  /// Selects which uploaded file is active. The Document card, Settings file
  /// chips and PDF preview selector all share this active file.
  void _selectActiveDocument(int index) {
    if (index < 0 || index >= _documents.length) return;
    if (index == _activeDocumentIndex) return;
    setState(() => _activeDocument = index);
    if (_previewScrollController.hasClients) {
      _previewScrollController.jumpTo(0);
    }
  }

  Widget _buildSettingsCard(BuildContext context, ColorScheme scheme) {
    final docs = _documents;
    if (docs.isEmpty) {
      return _SectionCard(
        icon: Icons.tune_rounded,
        title: 'Settings',
        child: _buildSettingsControls(context, scheme, _options),
      );
    }
    final multiple = docs.length > 1;
    final index = _activeDocumentIndex;
    final doc = docs[index];
    return _SectionCard(
      icon: Icons.tune_rounded,
      title: 'Settings',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (multiple) ...[
            Text(
              _syncAllSettings
                  ? 'Same print settings are applied to every file. '
                        'Choose a file to view or edit them:'
                  : 'Each file keeps its own print settings and page '
                        'selection. Choose a file to edit:',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            Listener(
              onPointerSignal: (event) {
                if (event is! PointerScrollEvent) return;
                final delta = event.scrollDelta;
                if (delta.dy == 0) return;
                // Claim the pointer signal through the resolver so ancestor
                // vertical scrollables (the Print page) don't also scroll.
                // Vertical wheel movement over the strip maps to horizontal
                // scrolling of the file chips.
                GestureBinding.instance.pointerSignalResolver.register(event, (
                  resolved,
                ) {
                  if (resolved is! PointerScrollEvent ||
                      !_settingsFileScrollController.hasClients) {
                    return;
                  }
                  final position = _settingsFileScrollController.position;
                  final next = (position.pixels + delta.dy).clamp(
                    position.minScrollExtent,
                    position.maxScrollExtent,
                  );
                  if (next != position.pixels) {
                    _settingsFileScrollController.jumpTo(next);
                  }
                });
              },
              child: Scrollbar(
                controller: _settingsFileScrollController,
                thumbVisibility: true,
                thickness: 4,
                radius: const Radius.circular(2),
                scrollbarOrientation: ScrollbarOrientation.bottom,
                child: SingleChildScrollView(
                  key: const ValueKey('settings-file-strip'),
                  controller: _settingsFileScrollController,
                  scrollDirection: Axis.horizontal,
                  physics: const ClampingScrollPhysics(),
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < docs.length; i++) ...[
                        if (i > 0) const SizedBox(width: 8),
                        ChoiceChip(
                          key: ValueKey('settings-file-${docs[i].name}'),
                          label: Text(
                            docs[i].name,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.visible,
                          ),
                          selected: i == index,
                          onSelected: _busy
                              ? null
                              : (_) => _selectActiveDocument(i),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Container(
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.28),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: scheme.outlineVariant.withValues(alpha: 0.6),
                ),
              ),
              child: SwitchListTile(
                key: const ValueKey('sync-all-settings'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                value: _syncAllSettings,
                onChanged: _busy ? null : _setSyncAllSettings,
                title: const Text('Apply same settings to all files'),
                subtitle: Text(
                  _syncAllSettings
                      ? 'On: every setting change and page selection applies '
                            'to all files. Turn off to edit files separately.'
                      : 'Off: each file has its own settings. Turning this on '
                            'copies the selected file’s settings to every file '
                            'and replaces existing page selections.',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ),
            const SizedBox(height: 14),
          ],
          KeyedSubtree(
            key: ValueKey('settings-panel-$index-${doc.name}'),
            child: _buildSettingsControls(
              context,
              scheme,
              _optionsFor(doc),
              doc: doc,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSettingsControls(
    BuildContext context,
    ColorScheme scheme,
    PrintOptions options, {
    _Document? doc,
  }) {
    final multiple = _documents.length > 1;
    void apply(PrintOptions next) {
      if (multiple && doc != null) {
        _updateFor(doc, next);
      } else {
        _update(next);
      }
    }

    final hasPages = doc != null && doc.pageCount != null;
    final rangeController = doc == null
        ? null
        : (_documents.length <= 1 ? _rangeController : doc.rangeController);

    final printSettings = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DropdownButtonFormField<PaperSize>(
          isExpanded: true,
          initialValue: options.paper,
          decoration: const InputDecoration(
            labelText: 'Paper size',
            prefixIcon: Icon(Icons.crop_portrait_rounded),
          ),
          items: [
            for (final paper in PaperSize.values)
              DropdownMenuItem(value: paper, child: Text(paper.label)),
          ],
          onChanged: _busy
              ? null
              : (value) {
                  if (value == null) return;
                  apply(options.copyWith(paper: value));
                },
        ),
        const SizedBox(height: 16),
        _label(context, 'Color'),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<ColorMode>(
            segments: const [
              ButtonSegment(
                value: ColorMode.color,
                icon: Icon(Icons.palette_outlined, size: 18),
                label: Text('Color'),
              ),
              ButtonSegment(
                value: ColorMode.monochrome,
                icon: Icon(Icons.contrast_rounded, size: 18),
                label: Text('Black & White'),
              ),
            ],
            selected: {options.colorMode},
            onSelectionChanged: _busy
                ? null
                : (selection) {
                    apply(options.copyWith(colorMode: selection.first));
                  },
          ),
        ),
        const SizedBox(height: 16),
        _label(context, 'Copies'),
        const SizedBox(height: 8),
        Row(
          children: [
            _stepButton(
              icon: Icons.remove_rounded,
              onTap: _busy || options.copies <= 1
                  ? null
                  : () => apply(options.copyWith(copies: options.copies - 1)),
            ),
            Expanded(
              child: Center(
                child: Text(
                  '${options.copies}',
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            _stepButton(
              icon: Icons.add_rounded,
              onTap: _busy || options.copies >= 99
                  ? null
                  : () => apply(options.copyWith(copies: options.copies + 1)),
            ),
          ],
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: options.reverse,
          onChanged: _busy
              ? null
              : (value) => apply(options.copyWith(reverse: value)),
          title: const Text('Reverse page order'),
          subtitle: Text(
            'Recommended for this printer (face-up tray).',
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
          ),
        ),
        const Divider(height: 28),
        DropdownButtonFormField<PrintQuality>(
          isExpanded: true,
          initialValue: options.quality,
          decoration: const InputDecoration(
            labelText: 'Quality',
            prefixIcon: Icon(Icons.high_quality_outlined),
          ),
          items: const [
            DropdownMenuItem(
              value: PrintQuality.normal,
              child: Text('Normal · 300 dpi'),
            ),
            DropdownMenuItem(
              value: PrintQuality.high,
              child: Text('High · 600 dpi'),
            ),
          ],
          onChanged: _busy
              ? null
              : (value) {
                  if (value == null) return;
                  apply(
                    options.copyWith(
                      quality: value,
                      dpi: value == PrintQuality.high ? 600 : 300,
                    ),
                  );
                },
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: options.pageNumbers,
          onChanged: _busy
              ? null
              : (value) {
                  apply(options.copyWith(pageNumbers: value));
                  // Refresh the preview so the stamped number is visible.
                  if (!multiple && _hasFiles) {
                    _loadPreview(reloadAll: true);
                  }
                },
          title: const Text('Page numbers'),
          subtitle: Text(
            'Print "Page N" at the bottom-right of each page '
            '(the original document page number).',
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
          ),
        ),
        if (hasPages) ...[
          const Divider(height: 28),
          DropdownButtonFormField<PageSelection>(
            isExpanded: true,
            key: ValueKey(
              'doc-selection-${doc.name}-${options.selection.name}',
            ),
            initialValue: options.selection,
            decoration: const InputDecoration(
              labelText: 'Pages',
              prefixIcon: Icon(Icons.filter_alt_outlined),
            ),
            items: [
              for (final selection in PageSelection.values)
                DropdownMenuItem(
                  value: selection,
                  child: Text(selection.label),
                ),
            ],
            onChanged: _busy
                ? null
                : (value) {
                    if (value == null) return;
                    _setDocSelection(doc, value);
                  },
          ),
          if (options.selection == PageSelection.custom) ...[
            const SizedBox(height: 12),
            TextField(
              key: ValueKey('doc-range-${doc.name}'),
              controller: rangeController,
              decoration: const InputDecoration(
                labelText: 'Page range',
                hintText: 'e.g. 1-3, 5, 8-10',
                helperText: 'Leave blank for all pages',
                prefixIcon: Icon(Icons.pin_outlined),
              ),
              onChanged: (value) => _setDocRange(doc, value),
            ),
          ],
        ],
        const Divider(height: 28),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: _busy ? null : _openDuplexGuide,
            icon: const Icon(Icons.auto_stories_outlined, size: 18),
            label: const Text('How to print on both sides'),
          ),
        ),
      ],
    );

    if (!hasPages) return printSettings;
    final pagesToPrint = _buildPagesSection(context, scheme, doc);
    return LayoutBuilder(
      builder: (context, constraints) {
        // Two columns once there is enough room; narrow phones stack the
        // Pages to print panel below the print settings.
        if (constraints.maxWidth < 720) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              printSettings,
              const SizedBox(height: 16),
              SizedBox(height: 360, child: pagesToPrint),
            ],
          );
        }
        // Keep both columns at the same height (the taller one wins).
        return _EqualHeightRow(
          gap: 24,
          children: [
            KeyedSubtree(
              key: const ValueKey('print-settings-column'),
              child: printSettings,
            ),
            KeyedSubtree(
              key: const ValueKey('pages-to-print-column'),
              child: pagesToPrint,
            ),
          ],
        );
      },
    );
  }

  /// Pinned to the bottom of the Print tab so the Print button is always
  /// reachable without scrolling.
  Widget _buildPrintBar(BuildContext context, ColorScheme scheme) {
    final canPrint = _hasPrintablePages && !_busy;
    Widget? message;
    if (_error != null) {
      message = _Banner(
        color: scheme.errorContainer,
        textColor: scheme.onErrorContainer,
        icon: Icons.error_outline_rounded,
        text: _error!,
        copyTooltip: 'Copy error and logs',
        onCopy: _copyError,
      );
    } else if (_success != null) {
      final success = _successPalette(scheme);
      message = _Banner(
        color: success.background,
        textColor: success.foreground,
        icon: Icons.check_circle_outline_rounded,
        text: _success!,
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surface,
        border: Border(
          top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.6)),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 12,
            offset: const Offset(0, -3),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1240),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (message != null) ...[message, const SizedBox(height: 12)],
                if (_busy)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      children: [
                        const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2.4),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            _stage.isEmpty ? 'Working...' : _stage,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ),
                      ],
                    ),
                  ),
                SizedBox(
                  height: 52,
                  child: FilledButton.icon(
                    onPressed: canPrint ? _print : null,
                    icon: const Icon(Icons.print_rounded),
                    label: Text(
                      _busy ? 'Working...' : 'Print',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Direct to printer · nothing leaves your network',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _label(BuildContext context, String text) {
    return Text(
      text,
      style: Theme.of(
        context,
      ).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
    );
  }

  Widget _stepButton({required IconData icon, VoidCallback? onTap}) {
    return IconButton.filledTonal(onPressed: onTap, icon: Icon(icon));
  }

  String _friendly(Object error) {
    final text = error.toString();
    return text.startsWith('Exception: ')
        ? text.substring('Exception: '.length)
        : text;
  }

  String _humanSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(0)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  void _log(String message) {
    final now = DateTime.now();
    final stamp = [
      now.hour,
      now.minute,
      now.second,
    ].map((v) => v.toString().padLeft(2, '0')).join(':');
    _logs.add('$stamp  $message');
    if (_logs.length > 400) {
      _logs.removeRange(0, _logs.length - 400);
    }
  }

  String _settingsSummary([PrintOptions? selected]) {
    final options = selected ?? _options;
    return [
      options.paper.label,
      options.colorMode.label,
      '${options.quality.label} ${options.dpi} dpi',
      '${options.copies} ${options.copies == 1 ? 'copy' : 'copies'}',
      options.selection.label,
      if (options.pageRange.trim().isNotEmpty)
        'range ${options.pageRange.trim()}',
      options.reverse ? 'reverse order' : 'normal order',
      if (options.pageNumbers) 'page numbers',
    ].join(' · ');
  }

  /// Compresses consecutive pages so "2, 4, 6" stays readable while long
  /// runs like "1-40" don't flood the report.
  String _compactPages(List<int> pages) => PrintOptions.formatPageRange(pages);

  /// Everything needed to report a problem: the error, current settings and
  /// the in-app log.
  String _diagnostics() {
    final buffer = StringBuffer()
      ..writeln('Universal Printer Application error report')
      ..writeln('Time: ${DateTime.now().toIso8601String()}')
      ..writeln();
    if (_error != null) {
      buffer
        ..writeln('Error: $_error')
        ..writeln();
    }
    buffer
      ..writeln('Printer: ${_options.printerUri}')
      ..writeln('Secure: ${_options.secure ? 'IPPS (TLS)' : 'IPP (plain)'}');
    if (_printer != null) {
      buffer.writeln(
        'Printer state: ${_printer!.state} · ${_printer!.reasons} · '
        '${_printer!.makeAndModel}',
      );
    } else if (_printerError != null) {
      buffer.writeln('Printer probe: $_printerError');
    }
    if (_documents.length == 1) {
      final doc = _documents.first;
      final size = doc.size;
      buffer.writeln(
        'File: ${doc.name}${size != null ? ' (${_humanSize(size)})' : ''}',
      );
      if (doc.pageCount != null) {
        buffer.writeln(
          'Pages: ${doc.pageCount} total · ${doc.selectedPages.length} selected',
        );
        final selected = doc.selectedPages.toList()..sort();
        if (selected.isNotEmpty) {
          buffer.writeln('Selected: ${_compactPages(selected)}');
        }
      }
    } else if (_documents.isNotEmpty) {
      buffer.writeln('Files: ${_documents.length}');
      for (final doc in _documents) {
        final selected = doc.selectedPages.toList()..sort();
        buffer.writeln(
          '  ${doc.name}: ${doc.pageCount ?? '?'} total · '
          '${selected.length} selected'
          '${selected.isNotEmpty ? ' (${_compactPages(selected)})' : ''}',
        );
      }
    }
    buffer
      ..writeln('Settings: ${_settingsSummary()}')
      ..writeln()
      ..writeln('Logs:');
    if (_logs.isEmpty) {
      buffer.writeln('(no logs)');
    } else {
      for (final line in _logs) {
        buffer.writeln(line);
      }
    }
    return buffer.toString();
  }

  Future<void> _copyError() async {
    await Clipboard.setData(ClipboardData(text: _diagnostics()));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('Error and logs copied to clipboard'),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }
}

/// Green "success" colours that stay readable in both themes.
({Color background, Color foreground}) _successPalette(ColorScheme scheme) {
  if (scheme.brightness == Brightness.dark) {
    return (
      background: const Color(0xFF16301F),
      foreground: const Color(0xFF9BE3B8),
    );
  }
  return (
    background: const Color(0xFFE8F5EE),
    foreground: const Color(0xFF14532D),
  );
}

/// Green "printer online" colours that stay readable in both themes.
({Color background, Color foreground}) _onlinePalette(ColorScheme scheme) {
  if (scheme.brightness == Brightness.dark) {
    return (
      background: const Color(0xFF16301F),
      foreground: const Color(0xFF7FD1A0),
    );
  }
  return (
    background: const Color(0xFFE8F5EE),
    foreground: const Color(0xFF1E7A46),
  );
}

/// One selected PDF/photo in the document list with its own full settings.
class _Document {
  _Document({required this.file, required this.name, required this.options}) {
    rangeController.text = options.pageRange;
  }

  final File file;
  final String name;
  PrintOptions options;
  int? size;
  int? pageCount;
  final TextEditingController rangeController = TextEditingController();
  final Set<int> selectedPages = <int>{};
  final Map<int, Future<Uint8List?>> previewFutures =
      <int, Future<Uint8List?>>{};
  String? error;

  void dispose() {
    rangeController.dispose();
  }
}

/// Two side-by-side children whose heights always match the taller one.
///
/// A plain [IntrinsicHeight] under-reports the height of some Material input
/// controls, so this measures both columns first and then gives both the same
/// tight height.
class _EqualHeightRow extends MultiChildRenderObjectWidget {
  const _EqualHeightRow({required this.gap, super.children});

  final double gap;

  @override
  _RenderEqualHeightRow createRenderObject(BuildContext context) =>
      _RenderEqualHeightRow(gap: gap);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderEqualHeightRow renderObject,
  ) {
    renderObject.gap = gap;
  }
}

class _EqualHeightRowParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderEqualHeightRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _EqualHeightRowParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _EqualHeightRowParentData> {
  _RenderEqualHeightRow({required double gap}) : _gap = gap;

  double _gap;

  set gap(double value) {
    if (_gap == value) return;
    _gap = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _EqualHeightRowParentData) {
      child.parentData = _EqualHeightRowParentData();
    }
  }

  @override
  void performLayout() {
    final left = firstChild;
    final right = left == null ? null : childAfter(left);
    if (left == null || right == null) {
      size = constraints.smallest;
      return;
    }
    final totalWidth = constraints.hasBoundedWidth ? constraints.maxWidth : 0.0;
    final columnWidth = math.max(0.0, (totalWidth - _gap) / 2);
    final loose = BoxConstraints(minWidth: columnWidth, maxWidth: columnWidth);

    // Measure both columns at their natural height.
    left.layout(loose, parentUsesSize: true);
    right.layout(loose, parentUsesSize: true);
    final leftHeight = left.size.height;
    final rightHeight = right.size.height;
    final height = leftHeight > rightHeight ? leftHeight : rightHeight;

    // Stretch only the shorter column to the taller column's height. The
    // taller one is already laid out at its natural height, so it does not
    // need to be laid out again.
    final tight = BoxConstraints.tightFor(width: columnWidth, height: height);
    if (leftHeight < height) {
      left.layout(tight, parentUsesSize: true);
    }
    if (rightHeight < height) {
      right.layout(tight, parentUsesSize: true);
    }
    (left.parentData as _EqualHeightRowParentData).offset = Offset.zero;
    (right.parentData as _EqualHeightRowParentData).offset = Offset(
      columnWidth + _gap,
      0,
    );
    size = constraints.constrain(Size(columnWidth * 2 + _gap, height));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    defaultPaint(context, offset);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return defaultHitTestChildren(result, position: position);
  }
}

class _SectionCard extends StatefulWidget {
  const _SectionCard({
    required this.icon,
    required this.title,
    required this.child,
    this.trailing,
    this.collapsible = false,
    this.embedded = false,
  });

  final IconData icon;
  final String title;
  final Widget child;
  final Widget? trailing;
  final bool collapsible;

  /// Renders as a flat subsection inside another card instead of its own Card.
  final bool embedded;

  @override
  State<_SectionCard> createState() => _SectionCardState();
}

class _SectionCardState extends State<_SectionCard> {
  late bool _expanded = true;

  void _toggle() {
    if (!widget.collapsible) return;
    setState(() => _expanded = !_expanded);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final header = Row(
      children: [
        Icon(widget.icon, size: 20, color: scheme.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            widget.title,
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
        ),
        if (widget.trailing != null) widget.trailing!,
        if (widget.collapsible) ...[
          const SizedBox(width: 4),
          Tooltip(
            message: _expanded
                ? 'Collapse ${widget.title}'
                : 'Expand ${widget.title}',
            child: Icon(
              _expanded
                  ? Icons.keyboard_arrow_down_rounded
                  : Icons.keyboard_arrow_right_rounded,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
    final headerWidget = widget.collapsible
        ? InkWell(
            onTap: _toggle,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: header,
            ),
          )
        : header;
    if (widget.embedded) {
      return LayoutBuilder(
        builder: (context, constraints) {
          // In the equal-height two-column layout the card gets a bounded
          // height; let its body fill the remaining space. While measuring
          // natural height (unbounded) the body takes only what it needs.
          final fillHeight = constraints.hasBoundedHeight;
          final body = Padding(
            padding: const EdgeInsets.only(top: 16),
            child: widget.child,
          );
          return Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.28),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: scheme.outlineVariant.withValues(alpha: 0.6),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                headerWidget,
                if (_expanded)
                  if (fillHeight) Expanded(child: body) else body,
              ],
            ),
          );
        },
      );
    }
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        headerWidget,
        ClipRect(
          child: AnimatedSize(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _expanded
                ? Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: widget.child,
                  )
                : const SizedBox(width: double.infinity),
          ),
        ),
      ],
    );
    final compact = MediaQuery.sizeOf(context).width < 620;
    return Card(
      margin: compact
          ? const EdgeInsets.symmetric(vertical: 4)
          : const EdgeInsets.all(4),
      child: Padding(padding: const EdgeInsets.all(20), child: content),
    );
  }
}

class _PrinterChip extends StatelessWidget {
  const _PrinterChip({
    required this.online,
    required this.checking,
    required this.label,
  });

  final bool online;
  final bool checking;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final onlineColor = _onlinePalette(scheme).foreground;
    final color = online ? onlineColor : scheme.outline;
    return Container(
      constraints: const BoxConstraints(maxWidth: 360),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (checking)
            const SizedBox(
              width: 10,
              height: 10,
              child: CircularProgressIndicator(strokeWidth: 1.6),
            )
          else
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: color,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    required this.color,
    required this.textColor,
    required this.icon,
    required this.text,
    this.onCopy,
    this.copyTooltip,
  });

  final Color color;
  final Color textColor;
  final IconData icon;
  final String text;
  final VoidCallback? onCopy;
  final String? copyTooltip;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: textColor),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: TextStyle(color: textColor, fontSize: 13)),
          ),
          if (onCopy != null) ...[
            const SizedBox(width: 8),
            IconButton(
              onPressed: onCopy,
              icon: const Icon(Icons.copy_rounded, size: 18),
              color: textColor,
              tooltip: copyTooltip ?? 'Copy',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            ),
          ],
        ],
      ),
    );
  }
}
