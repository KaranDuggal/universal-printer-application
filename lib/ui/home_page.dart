import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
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
  File? _file;
  String? _fileName;
  int? _fileSize;
  int? _pageCount;
  final Map<int, Future<Uint8List?>> _previewFutures =
      <int, Future<Uint8List?>>{};
  final ScrollController _previewScrollController = ScrollController();
  double _previewZoom = 1.0;
  static const double _minPreviewZoom = 0.5;
  static const double _maxPreviewZoom = 3.0;
  static const double _previewZoomStep = 0.25;
  final Set<int> _selectedPages = <int>{};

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
    _hostController.dispose();
    _rangeController.dispose();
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

  Future<void> _pickFile() async {
    const group = XTypeGroup(
      label: 'PDF or photo',
      extensions: ['pdf', 'jpg', 'jpeg', 'png'],
      mimeTypes: ['application/pdf', 'image/jpeg', 'image/png'],
    );
    final picked = await openFile(acceptedTypeGroups: const [group]);
    if (picked == null) return;

    await _openFile(File(picked.path), picked.name);
  }

  static const Set<String> _supportedExtensions = {'pdf', 'jpg', 'jpeg', 'png'};

  /// Opens the first supported PDF/photo dropped onto the window.
  Future<void> _handleDrop(DropDoneDetails details) async {
    if (!mounted) return;
    setState(() => _draggingFile = false);
    if (_busy) return;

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
      final resolved = file;
      await _openFile(resolved, name);
      return;
    }

    setState(() {
      _error = 'Only PDF, JPG and PNG files can be printed.';
      _success = null;
    });
  }

  /// Loads [file] into the page, whether picked in-app or received from
  /// another app.
  Future<void> _openFile(File file, String name) async {
    if (!await file.exists()) {
      _log('File not found: ${file.path}');
      if (mounted) setState(() => _error = 'Could not open that file.');
      return;
    }

    _log('Selected file: $name');

    setState(() {
      _file = file;
      _fileName = name;
      _previewFutures.clear();
      _previewZoom = 1.0;
      _pageCount = null;
      _selectedPages.clear();
      _error = null;
      _success = null;
      _jobId = null;
    });

    try {
      final length = await file.length();
      if (!mounted) return;
      _log('File size: ${_humanSize(length)}');
      setState(() => _fileSize = length);
    } catch (_) {}

    await _loadPreview();
  }

  /// Lazily renders (and caches) one page for the vertical preview list.
  Future<Uint8List?> _previewFutureFor(int page) {
    final file = _file;
    if (file == null) return Future<Uint8List?>.value(null);
    return _previewFutures.putIfAbsent(
      page,
      () => _service.previewPage(input: file, options: _options, page: page),
    );
  }

  Future<void> _loadPreview() async {
    if (_file == null) return;
    setState(() {
      _busy = true;
      _stage = 'Loading preview...';
      _error = null;
    });
    try {
      final previousCount = _pageCount;
      _log('Loading preview · ${_settingsSummary()}');
      final outcome = await _service.preview(input: _file!, options: _options);
      if (!mounted) return;
      _log('Loaded ${outcome.pageCount} page(s)');
      setState(() {
        _previewFutures.clear();
        if (outcome.pngBytes != null) {
          _previewFutures[1] = Future<Uint8List?>.value(outcome.pngBytes);
        }
        _pageCount = outcome.pageCount;
        if (previousCount != outcome.pageCount) {
          _selectedPages
            ..clear()
            ..addAll(_options.filterPages(outcome.pageCount));
        }
      });
    } catch (e) {
      if (!mounted) return;
      _log('Preview failed: ${_friendly(e)}');
      setState(() => _error = _friendly(e));
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _stage = '';
        });
      }
    }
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
    setState(() {
      _file = file;
      _fileName = record.fileName;
      _fileSize = null;
      _pageCount = null;
      _previewFutures.clear();
      _previewZoom = 1.0;
      _options = options;
      _setRangeText(options.pageRange);
      _selectedPages
        ..clear()
        ..addAll(remaining);
      _jobId = record.id;
      _error = null;
      _success = null;
    });
    try {
      final length = await file.length();
      if (!mounted) return;
      setState(() => _fileSize = length);
    } catch (_) {}
    await _loadPreview();
  }

  Future<void> _print() async {
    final file = _file;
    if (file == null || _selectedPages.isEmpty) return;
    final initialOrder = _orderedSelection();
    final id = _jobId ?? '${DateTime.now().microsecondsSinceEpoch}';
    _jobId = id;
    PrintJobRecord? existing;
    for (final record in _history) {
      if (record.id == id) {
        existing = record;
        break;
      }
    }
    // Continuing the same remaining pages keeps the pages accepted earlier in
    // the totals, so history moves from "2 of 5 sent" to "5 of 5 sent" rather
    // than resetting. If the user picked a different set, start a fresh count.
    final samePages =
        existing != null &&
        initialOrder.length == existing.remainingPages.length &&
        initialOrder.toSet().containsAll(existing.remainingPages);
    final priorSent = samePages ? existing.sentPages : 0;
    final total = priorSent + initialOrder.length;
    final createdAt = existing?.createdAt ?? DateTime.now();
    final fileName =
        _fileName ??
        (file.uri.pathSegments.isEmpty
            ? 'document'
            : file.uri.pathSegments.last);
    var sentPages = priorSent;
    var remainingPages = List<int>.from(initialOrder);

    PrintJobRecord buildRecord(PrintJobStatus status, {String? error}) =>
        PrintJobRecord(
          id: id,
          filePath: file.path,
          fileName: fileName,
          createdAt: createdAt,
          updatedAt: DateTime.now(),
          options: _options,
          totalPages: total,
          sentPages: sentPages,
          remainingPages: List<int>.from(remainingPages),
          status: status,
          error: error,
        );

    setState(() {
      _busy = true;
      _error = null;
      _success = null;
      _stage = 'Starting...';
    });
    _upsertRecord(buildRecord(PrintJobStatus.printing));
    try {
      _log(
        'Print requested · ${_selectedPages.length} page(s) selected · '
        '${_settingsSummary()}',
      );
      await PrintKeepAlive.start(
        title: 'Printing $fileName',
        text:
            'You can minimize the app or turn off the screen — '
            'printing continues in the background.',
      );
      var lastStage = '';
      final outcome = await _service.print(
        input: file,
        options: _options,
        pages: _selectedPages,
        onStage: (stage) {
          if (stage != lastStage) {
            lastStage = stage;
            _log(stage);
          }
          if (mounted) setState(() => _stage = stage);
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
      _jobId = null;
      final jobIds = [
        for (final response in outcome.responses)
          if (response.integer('job-id') != null) response.integer('job-id')!,
      ];
      final order = outcome.order.join(', ');
      final jobsLabel = jobIds.isEmpty
          ? ''
          : jobIds.length == 1
          ? ' · job #${jobIds.first}'
          : ' · jobs ${jobIds.map((id) => '#$id').join(', ')}';
      _log(
        'Job${jobIds.length > 1 ? 's' : ''} sent$jobsLabel · '
        '${outcome.pageCount} page(s) · order ${outcome.order.first}..'
        '${outcome.order.last}',
      );
      setState(() {
        _success =
            'Sent ${outcome.pageCount} page(s)$jobsLabel.\n'
            'Page order: $order';
      });
      await _probe();
    } catch (e) {
      if (!mounted) return;
      final message = _friendly(e);
      _log('Print failed: $message');
      _upsertRecord(buildRecord(PrintJobStatus.failed, error: message));
      setState(() => _error = message);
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

  void _update(PrintOptions next) {
    final filtersChanged =
        next.selection != _options.selection ||
        next.pageRange != _options.pageRange;
    setState(() {
      _options = next;
      if (filtersChanged && _pageCount != null) {
        // Filter/range changes reset the manual page selection.
        _selectedPages
          ..clear()
          ..addAll(_options.filterPages(_pageCount!));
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

  /// Manual tick/un-tick: switch the dropdown to "Custom page range" and
  /// rewrite the range field so it matches the ticked pages exactly.
  void _applyManualSelection(VoidCallback change) {
    setState(() {
      change();
      _options = _options.withManualPages(_selectedPages);
      _setRangeText(_options.pageRange);
    });
  }

  List<int> _orderedSelection() {
    final sorted = _selectedPages.toList()..sort();
    return _options.reverse ? sorted.reversed.toList() : sorted;
  }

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
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1240),
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final wide = constraints.maxWidth >= 940;
                          final fileCard = _buildFileCard(context, scheme);
                          final pagesCard = _pageCount != null
                              ? _buildPagesCard(context, scheme)
                              : null;
                          final orderCard = _buildOrderCard(context, scheme);
                          final historyCard = _history.isNotEmpty
                              ? _buildHistoryCard(context, scheme)
                              : null;
                          final printerCard = _buildPrinterCard(
                            context,
                            scheme,
                          );
                          final settingsCard = _buildSettingsCard(
                            context,
                            scheme,
                          );
                          if (wide) {
                            final left = Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                fileCard,
                                const SizedBox(height: 16),
                                if (pagesCard != null) ...[
                                  pagesCard,
                                  const SizedBox(height: 16),
                                ],
                                orderCard,
                                if (historyCard != null) ...[
                                  const SizedBox(height: 16),
                                  historyCard,
                                ],
                              ],
                            );
                            final right = Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                printerCard,
                                const SizedBox(height: 16),
                                settingsCard,
                              ],
                            );
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(flex: 3, child: left),
                                const SizedBox(width: 20),
                                Expanded(flex: 2, child: right),
                              ],
                            );
                          }
                          // Phone layout: document → settings → pages → order →
                          // printer (history stays at the end when present).
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              fileCard,
                              const SizedBox(height: 16),
                              settingsCard,
                              if (pagesCard != null) ...[
                                const SizedBox(height: 16),
                                pagesCard,
                              ],
                              const SizedBox(height: 16),
                              orderCard,
                              if (historyCard != null) ...[
                                const SizedBox(height: 16),
                                historyCard,
                              ],
                              const SizedBox(height: 16),
                              printerCard,
                            ],
                          );
                        },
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
        final compact = constraints.maxWidth < 620;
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
    final hasFile = _file != null;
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
                      'Choose a PDF or photo',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'PDF · JPG · PNG · or drag and drop a file here',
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
          : Row(
              children: [
                Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(
                    Icons.insert_drive_file_rounded,
                    color: scheme.primary,
                    size: 30,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _fileName ?? 'Selected file',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        [
                          if (_pageCount != null) '$_pageCount pages',
                          if (_fileSize != null) _humanSize(_fileSize!),
                        ].join(' · '),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh preview',
                  onPressed: _busy ? null : _loadPreview,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
    );
  }

  Widget _buildPagesCard(BuildContext context, ColorScheme scheme) {
    final total = _pageCount;
    if (total == null) return const SizedBox.shrink();
    final selected = _selectedPages.length;

    return _SectionCard(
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
          '$selected of $total',
          style: TextStyle(
            color: scheme.primary,
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              TextButton(
                onPressed: _busy
                    ? null
                    : () => _applyManualSelection(() {
                        _selectedPages.addAll(
                          List<int>.generate(total, (i) => i + 1),
                        );
                      }),
                child: const Text('Select all'),
              ),
              TextButton(
                onPressed: _busy
                    ? null
                    : () => _applyManualSelection(_selectedPages.clear),
                child: const Text('Clear'),
              ),
              const Spacer(),
              Flexible(
                child: Text(
                  'Tap a page to include or exclude it',
                  textAlign: TextAlign.right,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 240),
            child: Scrollbar(
              child: SingleChildScrollView(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (var page = 1; page <= total; page++)
                      _pageTile(context, scheme, page),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _pageTile(BuildContext context, ColorScheme scheme, int page) {
    final selected = _selectedPages.contains(page);
    return MouseRegion(
      cursor: _busy ? SystemMouseCursors.basic : SystemMouseCursors.click,
      child: GestureDetector(
        onTap: _busy
            ? null
            : () => _applyManualSelection(() {
                if (selected) {
                  _selectedPages.remove(page);
                } else {
                  _selectedPages.add(page);
                }
              }),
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
    if (_file == null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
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

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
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
                      Icons.insert_drive_file_rounded,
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
                          _fileName ?? 'Selected document',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall
                              ?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          [
                            if (_pageCount != null) '$_pageCount pages',
                            if (_fileSize != null) _humanSize(_fileSize!),
                          ].join(' · '),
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

  void _setPreviewZoom(double zoom) {
    final next = zoom.clamp(_minPreviewZoom, _maxPreviewZoom).toDouble();
    if (next == _previewZoom) return;
    setState(() => _previewZoom = next);
  }

  Widget _buildPreviewToolbar(BuildContext context, ColorScheme scheme) {
    final total = _pageCount;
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
            Text(
              total == null
                  ? 'Loading pages...'
                  : '$total page(s) · scroll vertically',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w500,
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
          onPressed: _busy ? null : _loadPreview,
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
    final total = _pageCount;
    if (total == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_busy)
              const CircularProgressIndicator(strokeWidth: 2.5)
            else
              Icon(
                Icons.picture_as_pdf_outlined,
                size: 42,
                color: scheme.outline,
              ),
            const SizedBox(height: 12),
            Text(
              _busy ? 'Loading pages...' : 'Preview is not available.',
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      );
    }
    if (total == 0) {
      return Center(
        child: Text(
          'This document has no pages.',
          style: Theme.of(
            context,
          ).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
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
                itemCount: total,
                separatorBuilder: (_, _) => const SizedBox(height: 18),
                itemBuilder: (context, index) =>
                    _buildPreviewPage(context, scheme, index + 1, pageWidth),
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
    int page,
    double pageWidth,
  ) {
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
                  Text(
                    'Page $page',
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _selectedPages.contains(page)
                          ? 'Selected for printing'
                          : 'Not selected for printing',
                      textAlign: TextAlign.end,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: _selectedPages.contains(page)
                            ? scheme.primary
                            : scheme.error,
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
                future: _previewFutureFor(page),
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
                                'Could not render page $page.',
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
    final pages = _pageCount;
    Widget body;
    if (pages == null) {
      body = Text(
        'Select a document to see the print order.',
        style: Theme.of(
          context,
        ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
      );
    } else {
      final order = _orderedSelection();
      final shown = order.length <= 16
          ? order.join('  →  ')
          : '${order.take(12).join('  →  ')}  →  …  →  ${order.last}';
      body = Column(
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

  Widget _buildSettingsCard(BuildContext context, ColorScheme scheme) {
    return _SectionCard(
      icon: Icons.tune_rounded,
      title: 'Settings',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DropdownButtonFormField<PaperSize>(
            isExpanded: true,
            initialValue: _options.paper,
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
                    _update(_options.copyWith(paper: value));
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
              selected: {_options.colorMode},
              onSelectionChanged: _busy
                  ? null
                  : (selection) {
                      _update(_options.copyWith(colorMode: selection.first));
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
                onTap: _busy || _options.copies <= 1
                    ? null
                    : () => _update(
                        _options.copyWith(copies: _options.copies - 1),
                      ),
              ),
              Expanded(
                child: Center(
                  child: Text(
                    '${_options.copies}',
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              _stepButton(
                icon: Icons.add_rounded,
                onTap: _busy || _options.copies >= 99
                    ? null
                    : () => _update(
                        _options.copyWith(copies: _options.copies + 1),
                      ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _options.reverse,
            onChanged: _busy
                ? null
                : (value) => _update(_options.copyWith(reverse: value)),
            title: const Text('Reverse page order'),
            subtitle: Text(
              'Recommended for this printer (face-up tray).',
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
            ),
          ),
          const Divider(height: 28),
          DropdownButtonFormField<PageSelection>(
            isExpanded: true,
            // Recreate the field when the selection changes programmatically
            // (e.g. manual page taps switch it to "Custom page range").
            key: ValueKey('pages-${_options.selection.name}'),
            initialValue: _options.selection,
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
                    // Presets start fresh; custom starts blank (= all pages)
                    // until the user types a range.
                    _setRangeText('');
                    _update(_options.copyWith(selection: value, pageRange: ''));
                  },
          ),
          if (_options.selection == PageSelection.custom) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _rangeController,
              decoration: const InputDecoration(
                labelText: 'Page range',
                hintText: 'e.g. 1-3, 5, 8-10',
                helperText: 'Leave blank for all pages',
                prefixIcon: Icon(Icons.pin_outlined),
              ),
              onChanged: (value) =>
                  _update(_options.copyWith(pageRange: value)),
            ),
          ],
          const SizedBox(height: 16),
          DropdownButtonFormField<PrintQuality>(
            isExpanded: true,
            initialValue: _options.quality,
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
                    _update(
                      _options.copyWith(
                        quality: value,
                        dpi: value == PrintQuality.high ? 600 : 300,
                      ),
                    );
                  },
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _options.pageNumbers,
            onChanged: _busy
                ? null
                : (value) {
                    _update(_options.copyWith(pageNumbers: value));
                    // Refresh the preview so the stamped number is visible.
                    if (_file != null) _loadPreview();
                  },
            title: const Text('Page numbers'),
            subtitle: Text(
              'Print "Page N" at the bottom-right of each page '
              '(the original document page number).',
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
            ),
          ),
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
      ),
    );
  }

  /// Pinned to the bottom of the Print tab so the Print button is always
  /// reachable without scrolling.
  Widget _buildPrintBar(BuildContext context, ColorScheme scheme) {
    final canPrint = _file != null && !_busy && _selectedPages.isNotEmpty;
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

  String _settingsSummary() {
    final options = _options;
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
    if (_fileName != null) {
      final size = _fileSize;
      buffer.writeln(
        'File: $_fileName${size != null ? ' (${_humanSize(size)})' : ''}',
      );
    }
    if (_pageCount != null) {
      buffer.writeln(
        'Pages: $_pageCount total · ${_selectedPages.length} selected',
      );
      final selected = _selectedPages.toList()..sort();
      if (selected.isNotEmpty) {
        buffer.writeln('Selected: ${_compactPages(selected)}');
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

class _SectionCard extends StatefulWidget {
  const _SectionCard({
    required this.icon,
    required this.title,
    required this.child,
    this.trailing,
    this.collapsible = false,
  });

  final IconData icon;
  final String title;
  final Widget child;
  final Widget? trailing;
  final bool collapsible;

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
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.collapsible)
              InkWell(
                onTap: _toggle,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: header,
                ),
              )
            else
              header,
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
        ),
      ),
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
