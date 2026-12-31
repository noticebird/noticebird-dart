import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:noticebird_flutter/noticebird_flutter.dart';
import 'package:noticebird_native_example/crash_lab.dart';
import 'package:noticebird_native_example/main.dart';
import 'package:noticebird_native_example/main_on_screen.dart' as on_screen;

import '../../../noticebird_flutter/test/support/fake_platforms.dart';
import '../../test/support/fake_native.dart';

void main() {
  tearDown(() => delivered.value = null);

  testWidgets('the lab says that reports go to the project', (tester) async {
    await tester.pumpWidget(const MyApp());
    expect(find.textContaining('your project in Noticebird'), findsOneWidget);
  });

  testWidgets('the lab on screen shows what the SDK would send', (
    tester,
  ) async {
    final storage = Directory.systemTemp.createTempSync('noticebird-lab-');
    addTearDown(() => storage.deleteSync(recursive: true));
    installFakePlatforms(supportPath: storage.path);
    FakeNative(storage).install();
    await on_screen.main();
    await tester.pumpAndSettle();
    expect(find.textContaining('nothing yet'), findsOneWidget);

    await Noticebird.captureException(
      StateError('boom'),
      StackTrace.fromString('#0 A.b (package:app/a.dart:1:1)'),
    );
    await tester.pumpAndSettle();

    expect(find.text('StateError'), findsOneWidget);
    await NoticebirdFlutter.resetForTesting();
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('the lab offers the native ends of a run', (tester) async {
    final calls = <String>[];
    const channel = MethodChannel('noticebird_native_example/lab');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await tester.pumpWidget(const MyApp());

    await tester.tap(find.text('Crashes'));
    await tester.pumpAndSettle();
    // Two crashes through dart:ffi, one through the example's MainActivity.
    expect(find.byType(FilledButton), findsNWidgets(3));
    await tester.tap(find.text('Uncaught JVM exception'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Hangs'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Block the main thread'));
    await tester.pump(const Duration(seconds: 1));
    expect(calls, ['jvmException', 'blockMainThread']);
  });
}
