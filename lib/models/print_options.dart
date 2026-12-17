enum ColorMode {
  color('Color'),
  monochrome('Black & White');

  const ColorMode(this.label);
  final String label;
}

enum PageSelection {
  all('All pages'),
  odd('Odd pages only'),
  even('Even pages only'),
  custom('Custom page range');

  const PageSelection(this.label);
  final String label;
}

enum PrintQuality {
  normal('Normal', 4),
  high('High', 5);

  const PrintQuality(this.label, this.ippValue);
  final String label;
  final int ippValue;
}

class PaperSize {
  const PaperSize(this.label, this.widthPt, this.heightPt);

  final String label;
  final double widthPt;
  final double heightPt;

  static const a4 = PaperSize('A4', 595.28, 841.89);
  static const a5 = PaperSize('A5', 419.53, 595.28);
  static const a6 = PaperSize('A6', 297.64, 419.53);
  static const letter = PaperSize('Letter', 612, 792);
  static const legal = PaperSize('Legal', 612, 1008);
  static const photo4x6 = PaperSize('4 x 6 in', 288, 432);
  static const photo5x7 = PaperSize('5 x 7 in', 360, 504);

  static const values = <PaperSize>[
    a4,
    a5,
    a6,
    letter,
    legal,
    photo4x6,
    photo5x7,
  ];
}

class PrintOptions {
  const PrintOptions({
    this.printerHost = '192.168.18.45',
    this.printerPort = 631,
    this.printerPath = '/ipp/print',
    this.paper = PaperSize.a4,
    this.colorMode = ColorMode.monochrome,
    this.copies = 1,
    this.reverse = false,
    this.pageRange = '',
    this.selection = PageSelection.all,
    this.quality = PrintQuality.normal,
    this.dpi = 300,
    this.secure = true,
    this.pageNumbers = false,
  });

  final String printerHost;
  final int printerPort;
  final String printerPath;
  final PaperSize paper;
  final ColorMode colorMode;
  final int copies;

  /// Send pages last-to-first. Needed for face-up printers that stack
  /// "lastToFirst" (e.g. Epson L3250) so the output ends up in reading order.
  final bool reverse;

  /// e.g. "1-3, 5, 8-10". Empty means every page.
  final String pageRange;

  final PageSelection selection;
  final PrintQuality quality;
  final int dpi;

  /// Most modern network printers require IPPS (TLS). If TLS fails we fall
  /// back to plain IPP automatically.
  final bool secure;

  /// Stamp `Page N` (the original document page number) at the bottom-right of
  /// every printed page. Useful for collating manual duplex jobs.
  final bool pageNumbers;

  String printerUriFor(bool secure) =>
      '${secure ? 'ipps' : 'ipp'}://$printerHost:$printerPort$printerPath';

  String get printerUri => printerUriFor(secure);

  PrintOptions copyWith({
    String? printerHost,
    int? printerPort,
    String? printerPath,
    PaperSize? paper,
    ColorMode? colorMode,
    int? copies,
    bool? reverse,
    String? pageRange,
    PageSelection? selection,
    PrintQuality? quality,
    int? dpi,
    bool? secure,
    bool? pageNumbers,
  }) {
    return PrintOptions(
      printerHost: printerHost ?? this.printerHost,
      printerPort: printerPort ?? this.printerPort,
      printerPath: printerPath ?? this.printerPath,
      paper: paper ?? this.paper,
      colorMode: colorMode ?? this.colorMode,
      copies: copies ?? this.copies,
      reverse: reverse ?? this.reverse,
      pageRange: pageRange ?? this.pageRange,
      selection: selection ?? this.selection,
      quality: quality ?? this.quality,
      dpi: dpi ?? this.dpi,
      secure: secure ?? this.secure,
      pageNumbers: pageNumbers ?? this.pageNumbers,
    );
  }

  /// Formats pages as a compact range string, e.g. `{2, 4, 6, 7, 8}` becomes
  /// `2, 4, 6-8`. Runs of three or more consecutive pages are collapsed.
  static String formatPageRange(Iterable<int> pages) {
    final sorted = pages.where((page) => page > 0).toSet().toList()..sort();
    if (sorted.isEmpty) return '';
    final buffer = StringBuffer();
    var index = 0;
    while (index < sorted.length) {
      var end = index;
      while (end + 1 < sorted.length && sorted[end + 1] == sorted[end] + 1) {
        end++;
      }
      if (buffer.isNotEmpty) buffer.write(', ');
      if (end - index >= 2) {
        buffer.write('${sorted[index]}-${sorted[end]}');
      } else {
        buffer.write(sorted.sublist(index, end + 1).join(', '));
      }
      index = end + 1;
    }
    return buffer.toString();
  }

  /// After the user manually ticks/unticks pages, the filter becomes a custom
  /// range whose text mirrors exactly what is selected.
  PrintOptions withManualPages(Set<int> pages) => copyWith(
        selection: PageSelection.custom,
        pageRange: formatPageRange(pages),
      );

  /// Parse the page range. Returns null when the field is blank/invalid,
  /// meaning "all pages".
  Set<int>? _parseRange(int pageCount) {
    final text = pageRange.trim();
    if (text.isEmpty) return null;

    final result = <int>{};
    for (final part in text.split(',')) {
      final token = part.trim();
      if (token.isEmpty) continue;
      if (token.contains('-')) {
        final bits = token.split('-');
        if (bits.length != 2) return null;
        final start = int.tryParse(bits[0].trim());
        final end = int.tryParse(bits[1].trim());
        if (start == null || end == null) return null;
        for (var p = start; p <= end; p++) {
          if (p >= 1 && p <= pageCount) result.add(p);
        }
      } else {
        final p = int.tryParse(token);
        if (p == null) return null;
        if (p >= 1 && p <= pageCount) result.add(p);
      }
    }
    return result.isEmpty ? null : result;
  }

  /// Pages matching the range + odd/even filter, ascending (ignores reverse).
  List<int> filterPages(int pageCount) {
    final range = _parseRange(pageCount);
    final pages = <int>[];
    for (var page = 1; page <= pageCount; page++) {
      if (range != null && !range.contains(page)) continue;
      switch (selection) {
        case PageSelection.odd:
          if (page.isEven) continue;
          break;
        case PageSelection.even:
          if (page.isOdd) continue;
          break;
        case PageSelection.all:
        case PageSelection.custom:
          break;
      }
      pages.add(page);
    }
    return pages;
  }

  /// The final 1-based page order implied by the filter.
  List<int> resolvePageOrder(int pageCount) {
    final pages = filterPages(pageCount);
    return reverse ? pages.reversed.toList() : pages;
  }

  /// Apply a manual page selection (from the UI) with reverse order.
  List<int> orderFor(Set<int> pages) {
    final sorted = pages.where((page) => page >= 1).toList()..sort();
    return reverse ? sorted.reversed.toList() : sorted;
  }
}
