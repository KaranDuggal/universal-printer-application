import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myprinter/ui/home_page.dart';

void main() {
  testWidgets('Print button stays visible while the Print tab scrolls',
      (tester) async {
    tester.view.physicalSize = const Size(480, 620);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      const MaterialApp(home: HomePage(bootstrapOnStart: false)),
    );
    await tester.pumpAndSettle();

    final printButton = find.widgetWithText(FilledButton, 'Print');
    expect(printButton, findsOneWidget);
    final before = tester.getRect(printButton);
    expect(before.bottom, lessThanOrEqualTo(620));
    expect(before.top, greaterThanOrEqualTo(0));

    // Scroll the settings content; the button should not move off-screen.
    await tester.drag(
      find.byType(SingleChildScrollView).first,
      const Offset(0, -400),
    );
    await tester.pumpAndSettle();

    expect(printButton.hitTestable(), findsOneWidget);
    final after = tester.getRect(printButton);
    expect(after.bottom, lessThanOrEqualTo(620));
    expect(after.top, greaterThanOrEqualTo(0));
    expect((after.top - before.top).abs(), lessThan(1));
  });
}
