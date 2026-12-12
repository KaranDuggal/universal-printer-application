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
