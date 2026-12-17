import 'package:flutter_test/flutter_test.dart';
import 'package:myprinter/models/print_options.dart';

void main() {
  group('resolvePageOrder', () {
    test('all pages in natural order by default', () {
      expect(const PrintOptions().resolvePageOrder(4), [1, 2, 3, 4]);
    });

    test('reverses for face-up trays', () {
      expect(
        const PrintOptions(reverse: true).resolvePageOrder(4),
        [4, 3, 2, 1],
      );
    });

    test('respects a page range', () {
      expect(
        const PrintOptions(pageRange: '2-3').resolvePageOrder(5),
        [2, 3],
      );
    });

    test('odd pages only', () {
      expect(
        const PrintOptions(selection: PageSelection.odd).resolvePageOrder(6),
        [1, 3, 5],
      );
    });

    test('even pages reversed', () {
      expect(
        const PrintOptions(
          selection: PageSelection.even,
          reverse: true,
        ).resolvePageOrder(6),
        [6, 4, 2],
      );
    });

    test('clamps out-of-range pages', () {
      expect(
        const PrintOptions(pageRange: '1-2, 99').resolvePageOrder(3),
        [1, 2],
      );
    });

    test('invalid range falls back to all pages', () {
      expect(
        const PrintOptions(pageRange: 'abc').resolvePageOrder(2),
        [1, 2],
      );
    });
  });

  test('defaults to Black & White', () {
    expect(const PrintOptions().colorMode, ColorMode.monochrome);
    expect(
      const PrintOptions().copyWith(colorMode: ColorMode.color).colorMode,
      ColorMode.color,
    );
  });

  group('custom page range', () {
    test('manual selection switches to custom and formats the range', () {
      const options = PrintOptions(selection: PageSelection.even);
      // Even pages from 2..10 with 2 unselected.
      final next = options.withManualPages({4, 6, 8, 10});
      expect(next.selection, PageSelection.custom);
      expect(next.pageRange, '4, 6, 8, 10');
    });

    test('formatPageRange collapses runs of three or more pages', () {
      expect(PrintOptions.formatPageRange({1, 3, 4, 5, 8, 9}), '1, 3-5, 8, 9');
      expect(PrintOptions.formatPageRange({}), '');
    });

    test('custom selection still supports range filtering', () {
      expect(
        const PrintOptions(
          selection: PageSelection.custom,
          pageRange: '2-4, 7',
        ).resolvePageOrder(8),
        [2, 3, 4, 7],
      );
    });
  });

  group('page numbers option', () {
    test('is off by default and can be toggled with copyWith', () {
      const options = PrintOptions();
      expect(options.pageNumbers, isFalse);
      expect(options.copyWith(pageNumbers: true).pageNumbers, isTrue);
      expect(options.copyWith(pageNumbers: true).reverse, isFalse);
    });
  });

  group('manual selection', () {
    test('orderFor sorts ascending without reverse', () {
      expect(
        const PrintOptions().orderFor({5, 2, 9, 1}),
        [1, 2, 5, 9],
      );
    });

    test('orderFor applies reverse to manual selection', () {
      expect(
        const PrintOptions(reverse: true).orderFor({2, 88, 90, 104}),
        [104, 90, 88, 2],
      );
    });

    test('filterPages ignores reverse so the UI can show natural order', () {
      expect(
        const PrintOptions(
          selection: PageSelection.even,
          reverse: true,
        ).filterPages(8),
        [2, 4, 6, 8],
      );
    });
  });

  group('paper sizes', () {
    test('A4 has portrait dimensions', () {
      expect(PaperSize.a4.widthPt, lessThan(PaperSize.a4.heightPt));
      expect(PaperSize.values.map((p) => p.label), contains('A4'));
    });
  });
}
