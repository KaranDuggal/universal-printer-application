import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myprinter/models/print_options.dart';
import 'package:myprinter/services/print_service.dart';
import 'package:myprinter/ui/home_page.dart';

class _FakePrintService extends PrintService {
  _FakePrintService({required this.duplex});

  final bool? duplex;

  @override
  Future<PrinterInfo> probe(PrintOptions options) async {
    return PrinterInfo(
      makeAndModel: 'Test Printer',
      state: 'idle',
      reasons: 'none',
      supportsDuplex: duplex,
    );
  }
}

Future<void> _pumpHome(WidgetTester tester, PrintService service) async {
  await tester.pumpWidget(
    MaterialApp(
      home: HomePage(service: service, bootstrapOnStart: false),
    ),
  );
  await tester.pump();
}

Future<void> _probe(WidgetTester tester) async {
  final button = find.text('Test');
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('shows the duplex guide automatically for a single-sided printer',
      (tester) async {
    await _pumpHome(tester, _FakePrintService(duplex: false));
    await _probe(tester);

    expect(find.text('Printing on both sides'), findsOneWidget);
    expect(find.text('Print the even pages'), findsOneWidget);
    expect(find.text('Flip the stack'), findsWidgets);
    expect(find.text('Print the odd pages'), findsOneWidget);

    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();
    expect(find.text('Printing on both sides'), findsNothing);
  });

  testWidgets('does not auto-open the guide for a duplex printer',
      (tester) async {
    await _pumpHome(tester, _FakePrintService(duplex: true));
    await _probe(tester);

    expect(find.text('Printing on both sides'), findsNothing);
    expect(find.text('Automatic duplex: supported'), findsOneWidget);
  });

  testWidgets('the settings button opens the guide manually', (tester) async {
    await _pumpHome(tester, _FakePrintService(duplex: true));

    final button = find.text('How to print on both sides');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(find.text('Printing on both sides'), findsOneWidget);
  });
}
