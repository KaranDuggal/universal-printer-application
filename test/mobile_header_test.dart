import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myprinter/ui/home_page.dart';

void main() {
  testWidgets('theme toggle stays visible on a narrow phone header',
      (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    var toggles = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(
          onToggleTheme: () => toggles++,
          bootstrapOnStart: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // No layout overflow on the phone-sized header.
    expect(tester.takeException(), isNull);

    final toggle = find.byTooltip('Switch to dark mode');
    expect(toggle, findsOneWidget);
    final rect = tester.getRect(toggle);
    expect(rect.left, greaterThanOrEqualTo(0));
    expect(rect.right, lessThanOrEqualTo(360));
    expect(rect.top, greaterThanOrEqualTo(0));

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(toggles, 1);
  });

  testWidgets('theme toggle is visible in dark mode on a phone',
      (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        themeMode: ThemeMode.dark,
        darkTheme: ThemeData.dark(useMaterial3: true),
        home: HomePage(bootstrapOnStart: false),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final toggle = find.byTooltip('Switch to light mode');
    expect(toggle, findsOneWidget);
    final rect = tester.getRect(toggle);
    expect(rect.left, greaterThanOrEqualTo(0));
    expect(rect.right, lessThanOrEqualTo(360));
  });
}
