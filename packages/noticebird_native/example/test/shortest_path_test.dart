// The shortest path of docs/integration.md, followed to the letter: the lab's
// main.dart is the guide's own code, and a run of that app that ends stuck in
// a loop gives the report the guide promises.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:noticebird_flutter/noticebird_flutter.dart';
import 'package:noticebird_native/noticebird_native.dart';
import 'package:noticebird_native_example/crash_lab.dart';
import 'package:noticebird_native_example/main.dart' as app;

import '../../../noticebird_cli/test/support/integration_guide.dart';
import '../../../noticebird_flutter/test/support/fake_platforms.dart';
import '../../test/support/fake_native.dart';

/// The marked regions of the lab's main.dart, without their indentation.
List<String> _regions() {
  final source = repositoryFile(
    'packages/noticebird_native/example/lib/main.dart',
  ).readAsStringSync();
  return [
    for (final region in RegExp(
      r'^( *)// #region \w+\n(.*?)^ *// #endregion$',
      multiLine: true,
      dotAll: true,
    ).allMatches(source))
      region[2]!.replaceAll(RegExp('^${region[1]}', multiLine: true), ''),
  ];
}

void main() {
  test('the guide shows the code of this app', () {
    final regions = _regions();
    expect(regions, hasLength(2));
    expect(guideCode('dart', section: 'The shortest path'), regions);
  });

  testWidgets(
    'a run that ends stuck in a loop is explained by the next start',
    (tester) async {
      const note = 'Call Jane about the invoice';
      final storage = Directory.systemTemp.createTempSync('noticebird-lab-');
      addTearDown(() => storage.deleteSync(recursive: true));
      installFakePlatforms(supportPath: storage.path);
      final native = FakeNative(storage, appVersion: '2.4.0', appBuild: '17')
        ..install();
      final posted = <String>[];
      final noticebird = MockClient((request) async {
        posted.add(request.body);
        return Response('', 202);
      });

      await runWithClient(app.main, () => noticebird);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), note);
      await tester.tap(find.text('Hangs'));
      await tester.pumpAndSettle();

      // The loop is real: from here no timer fires and no frame is drawn. The
      // system's kill comes from outside it. What a kill leaves is what the
      // run had written by then, so its files are taken away at that moment,
      // in the middle of the loop.
      final lab = tester.state<HangsPageState>(find.byType(HangsPage)).lab;
      final runId = 'b' * 32;
      final hangAt = DateTime.now().toUtc();
      final stuck = Stopwatch()..start();
      DateTime? killedAt;
      var rounds = 0;
      lab.stream.listen((_) {
        rounds++;
        if (killedAt != null || stuck.elapsedMilliseconds < 1800) return;
        killedAt = DateTime.now().toUtc();
        native.endCurrentRunAs(
          runId,
          startedAtMs: hangAt.millisecondsSinceEpoch - 60000,
        );
        lab.close();
      });
      await tester.tap(find.text('Loop in Dart without end'));
      await tester.pump();
      expect(killedAt, isNotNull);
      expect(rounds, greaterThan(CrashEvent.maxBreadcrumbs));
      await NoticebirdFlutter.resetForTesting();
      await tester.pump(const Duration(milliseconds: 500));
      expect(posted, isEmpty);

      // The next start, with the report iOS kept of the kill. A test is a debug
      // build, which delivers only when it is told to.
      native
        ..startedAtMs = killedAt!.millisecondsSinceEpoch + 5000
        ..inbox.add({
          'recordVersion': 1,
          'recordId': 'c' * 64,
          'kind': 'watchdogKill',
          'source': 'metricKit',
          'occurredAtMs': hangAt.millisecondsSinceEpoch - 3600000,
          'machException': 'EXC_CRASH',
          'signal': 'SIGKILL',
          'terminationCode': '0x8badf00d',
          'termination': {'state': 'recognized', 'namespace': 'FRONTBOARD'},
          'mainThreadHang': {
            'startedAtMs': hangAt.millisecondsSinceEpoch,
            'durationMs': 1800,
          },
          'runId': runId,
        });
      await tester.runAsync(() async {
        await NoticebirdFlutter.start(
          apiUrl: CrashHttpTransport.hostedApiUrl,
          publishableKey: 'noticebird_pk_example00000000000000000',
          appName: 'my_app',
          httpClient: noticebird,
          nativeCrashes: NativeCrashCapture(includeDebugBuilds: true),
        );
        for (var tries = 0; native.settled.isEmpty && tries < 500; tries++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        await NoticebirdFlutter.resetForTesting();
      });

      expect(native.settled, [('c' * 64, true)]);
      final event = jsonDecode(posted.single) as Map<String, dynamic>;
      expect(event['severity'], 'fatal');
      expect(event['app']['release'], 'my_app@2.4.0+17');
      expect(event['routeTemplate'], '/hangs');

      // How it ended.
      final how = event['native'] as Map<String, dynamic>;
      expect(how['kind'], 'watchdogKill');
      expect(how['terminationCode'], '0x8badf00d');
      expect(how['termination'], {
        'state': 'recognized',
        'namespace': 'FRONTBOARD',
      });
      expect(how['mainThreadHang'], {
        'startedAt': DateTime.fromMillisecondsSinceEpoch(
          hangAt.millisecondsSinceEpoch,
          isUtc: true,
        ).toIso8601String(),
        'durationMs': 1800,
      });
      expect(how['occurredAtEstimated'], isTrue);

      // What the app did: up to at most 500 ms before the end, and room for a
      // machine that is busy.
      final steps = (event['breadcrumbs'] as List).cast<Map<String, dynamic>>();
      for (final last in [steps.last['at'], how['lastAliveAt']]) {
        expect(
          killedAt!.difference(DateTime.parse(last as String)),
          lessThan(const Duration(milliseconds: 700)),
        );
      }
      expect(steps.last, {
        'at': anything,
        'message': 'LabBloc changed',
        'action': 'bloc.LabBloc',
        'category': 'bloc',
        'details': {'event': 'LoopChosen', 'state': 'LabLooping'},
      });
      // The loop did not push out the last state of another bloc, nor the
      // page.
      Map<String, dynamic> lastOf(String action) =>
          steps.lastWhere((step) => step['action'] == action);
      expect(lastOf('bloc.NoteCubit')['details'], {'state': 'NoteWritten'});
      expect(lastOf('route.push')['details'], {'route': '/hangs', 'from': '/'});

      // Nothing the app did not choose.
      expect(posted.single, isNot(contains('Jane')));
      expect(event.keys, isNot(contains('user')));
      expect(event.keys, isNot(contains('diagnostics')));
      expect(event['extra'] ?? const {}, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
}
