import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myprinter/models/print_options.dart';
import 'package:myprinter/services/print_service.dart';
import 'package:myprinter/ui/home_page.dart';

class _FakePreviewService extends PrintService {
  @override
  Future<PreviewOutcome> preview({
    required File input,
    required PrintOptions options,
  }) async {
    return const PreviewOutcome(pageCount: 3, pngBytes: null);
  }

  @override
  Future<Uint8List?> previewPage({
    required File input,
    required PrintOptions options,
    required int page,
  }) async {
    return null;
  }
}

Future<void> _settleIo(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

Future<void> _sendDropMessage(
  WidgetTester tester,
  String method,
  Object? args,
) async {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final completer = <ByteData?>[];
  await messenger.handlePlatformMessage(
    'desktop_drop',
    const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
    (data) => completer.add(data),
  );
}

void main() {
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('drag_drop_test_');
    file = File('${dir.path}${Platform.pathSeparator}dropped.pdf')
      ..writeAsStringSync('%PDF-1.4\n');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  testWidgets('dropping a supported file opens it and shows the overlay', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(service: _FakePreviewService(), bootstrapOnStart: false),
      ),
    );
    await tester.pumpAndSettle();

    final target = tester.getRect(find.byType(DropTarget).first);
    final point = target.center;

    // Drag enters the Print tab: overlay becomes visible.
    await _sendDropMessage(tester, 'entered', [point.dx, point.dy]);
    await tester.pumpAndSettle();
    expect(find.text('Drop to open'), findsOneWidget);

    // Drop the PDF.
    await _sendDropMessage(tester, 'performOperation', [file.path]);
    await _settleIo(tester);

    expect(find.text('Drop to open'), findsNothing);
    expect(find.text('dropped.pdf'), findsOneWidget);
    expect(find.text('Pages to print'), findsOneWidget);
    expect(find.textContaining('3 pages'), findsOneWidget);
  });

  testWidgets('dropping an unsupported file shows a clear error', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final txt = File('${dir.path}${Platform.pathSeparator}notes.txt')
      ..writeAsStringSync('hello');

    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(service: _FakePreviewService(), bootstrapOnStart: false),
      ),
    );
    await tester.pumpAndSettle();

    final target = tester.getRect(find.byType(DropTarget).first);
    final point = target.center;
    await _sendDropMessage(tester, 'entered', [point.dx, point.dy]);
    await tester.pumpAndSettle();
    await _sendDropMessage(tester, 'performOperation', [txt.path]);
    await tester.pumpAndSettle();

    expect(
      find.text('Only PDF, JPG and PNG files can be printed.'),
      findsOneWidget,
    );
    expect(find.text('notes.txt'), findsNothing);
  });
}
