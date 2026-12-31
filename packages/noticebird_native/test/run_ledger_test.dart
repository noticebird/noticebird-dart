import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:noticebird/noticebird.dart';
import 'package:noticebird/src/breadcrumbs/run_trail.dart';
import 'package:noticebird/src/protocol/native_crash_event.dart';
import 'package:noticebird_native/src/native_crash_record_codec.dart';
import 'package:noticebird_native/src/run_ledger.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

const _app = AppMetadata(
  name: 'test-app',
  version: '1.4.0',
  build: '140',
  release: 'test-app@1.4.0+140',
);
const _platform = PlatformMetadata(
  platform: CrashPlatform.ios,
  osVersion: '26.5.2',
  deviceClass: 'mobile',
);

NativeRunInfo _run({
  CrashPrivacyProfile profile = CrashPrivacyProfile.privacyDefault,
}) => NativeRunInfo(
  sessionId: 'run_0000000000000001',
  app: _app,
  platform: _platform,
  privacyProfile: profile,
);

TypedBreadcrumb _crumb(int index) => TypedBreadcrumb(
  at: DateTime.utc(2026, 9, 25, 8, 0, index),
  message: 'm' * 200,
  action: 'tap.button_$index',
  category: 'ui',
  level: BreadcrumbLevel.info,
  details: {'feature': 'f' * 40, 'operation': 'o' * 40, 'component': 'c' * 40},
);

final _stuckRunId = 'c' * 32;

/// A run whose event loop never turns again: each microtask records a step and
/// schedules the next, so no timer fires.
void _stuckInMicrotasks(({String directory, SendPort started}) run) {
  final entry = RunLedger(
    directory: Directory(run.directory),
    runId: _stuckRunId,
    engineId: 'e1',
    run: _run(),
  )..recordStart();
  final steps = <TypedBreadcrumb>[];
  void step() {
    steps.add(TypedBreadcrumb(at: DateTime.now().toUtc(), message: 'Emitted'));
    if (steps.length > CrashEvent.maxBreadcrumbs) steps.removeAt(0);
    entry.update(() => NativeRunState(breadcrumbs: steps));
    sleep(const Duration(milliseconds: 1));
    scheduleMicrotask(step);
  }

  run.started.send(null);
  scheduleMicrotask(step);
}

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('crash-native-ledger-');
  });

  tearDown(() => root.deleteSync(recursive: true));

  void writeRun(
    String runId, {
    required int startedAtMs,
    bool debugBuild = false,
    String appVersion = '1.4.0',
    String appBuild = '140',
  }) {
    final file = File('${root.path}/runs/$runId/run.json')
      ..parent.createSync(recursive: true);
    file.writeAsStringSync(
      jsonEncode({
        'version': 1,
        'runId': runId,
        'pid': 4312,
        'startedAtMs': startedAtMs,
        'appVersion': appVersion,
        'appBuild': appBuild,
        'debugBuild': debugBuild,
      }),
    );
  }

  Map<String, Object?> engineJson(String runId, String engineId) =>
      jsonDecode(
            File(
              '${root.path}/runs/$runId/engine-$engineId.json',
            ).readAsStringSync(),
          )
          as Map<String, Object?>;

  RunLedger ledger({
    DateTime Function()? clock,
    String runId = 'run-current',
    CrashPrivacyProfile profile = CrashPrivacyProfile.privacyDefault,
    Duration Function()? elapsed,
  }) => RunLedger(
    directory: root,
    runId: runId,
    engineId: 'e1',
    run: _run(profile: profile),
    clock: clock ?? () => DateTime.utc(2026, 9, 25, 9),
    elapsed: elapsed,
  );

  test('start writes the engine record at once, atomically', () {
    ledger().recordStart(foreground: true);

    final json = engineJson('run-current', 'e1');
    expect(json['version'], 1);
    expect(json['sessionId'], 'run_0000000000000001');
    expect(json['app'], _app.toJson());
    expect(json['platform'], _platform.toJson());
    expect(json['foreground'], isTrue);
    expect(json['delivers'], isFalse);
    expect(
      json['updatedAtMs'],
      DateTime.utc(2026, 9, 25, 9).millisecondsSinceEpoch,
    );
    final leftovers = Directory(
      '${root.path}/runs/run-current',
    ).listSync().where((entry) => entry.path.endsWith('.tmp'));
    expect(leftovers, isEmpty);
  });

  test('a change is written at once when the last write is 500 ms ago, and '
      'otherwise when that has passed, whatever changes meanwhile', () {
    fakeAsync((async) {
      final entry = ledger(elapsed: () => async.elapsed)..recordStart();
      var state = NativeRunState(routeTemplate: '/a', breadcrumbs: [_crumb(1)]);
      Object? written() => engineJson('run-current', 'e1')['routeTemplate'];

      async.elapse(const Duration(milliseconds: 300));
      entry.update(() => state);
      async.elapse(const Duration(milliseconds: 199));
      state = NativeRunState(
        routeTemplate: '/b',
        breadcrumbs: [_crumb(1), _crumb(2)],
      );
      entry.update(() => state);
      expect(written(), isNull);

      async.elapse(const Duration(milliseconds: 1));
      expect(written(), '/b', reason: 'the later change did not put it off');
      expect(engineJson('run-current', 'e1')['breadcrumbs'], hasLength(2));

      async.elapse(const Duration(milliseconds: 500));
      state = const NativeRunState(routeTemplate: '/c');
      entry.update(() => state);
      expect(written(), '/c', reason: 'written by the call itself');
      expect(async.pendingTimers, isEmpty);
    });
  });

  test(
    'a change the state itself makes while it is written writes no more',
    () {
      fakeAsync((async) {
        final entry = ledger(elapsed: () => async.elapsed)..recordStart();
        var reads = 0;
        NativeRunState state() {
          reads++;
          entry.update(state);
          return const NativeRunState(routeTemplate: '/a');
        }

        async.elapse(const Duration(seconds: 1));
        entry.update(state);
        async.elapse(const Duration(seconds: 10));
        expect(reads, 1);
      });
    },
  );

  test('a run stuck in microtasks leaves its steps up to 500 ms before it was '
      'killed, and the report of its hang carries them', () async {
    final started = ReceivePort();
    final stopped = ReceivePort();
    final isolate = await Isolate.spawn(_stuckInMicrotasks, (
      directory: root.path,
      started: started.sendPort,
    ), onExit: stopped.sendPort);
    await started.first;
    await Future<void>.delayed(const Duration(milliseconds: 1800));
    final killedAt = DateTime.now().toUtc();
    isolate.kill(priority: Isolate.immediate);
    await stopped.first.timeout(const Duration(seconds: 10));

    // What the next run reads: the ledger, and the report the native side
    // matched to the hang.
    writeRun(_stuckRunId, startedAtMs: killedAt.millisecondsSinceEpoch - 60000);
    final runs = readRunLedger(
      root,
      currentRunId: 'run-current',
      includeDebugBuilds: false,
    );
    final startedAtMs = killedAt.millisecondsSinceEpoch - 1800;
    CrashEvent eventOf(Map<String, Object?> report) => buildNativeCrashEvent(
      decodeNativeCrashRecord({
        'recordVersion': 1,
        'recordId': 'ab' * 32,
        'occurredAtMs': killedAt.millisecondsSinceEpoch,
        'runId': _stuckRunId,
        ...report,
      })!,
      runs,
      privacyProfile: CrashPrivacyProfile.privacyDefault,
      withDiagnostics: false,
    )!;
    final killed = eventOf({
      'kind': 'anr',
      'source': 'exitInfo',
      'mainThreadHang': {'startedAtMs': startedAtMs, 'durationMs': 1800},
    });
    expect(killed.nativeCrash!.mainThreadHang!.durationMs, 1800);
    final watched = eventOf({
      'kind': 'hang',
      'source': 'hangWatch',
      'durationMs': 1800,
    });
    for (final event in [killed, watched]) {
      expect(
        killedAt.difference(event.breadcrumbs.last.at),
        // The interval, and room for a machine that is busy.
        lessThan(RunLedger.writeInterval + const Duration(milliseconds: 200)),
      );
    }
  });

  test('a lifecycle change and delivery are written at once', () {
    fakeAsync((async) {
      final entry = ledger()..recordStart(foreground: true);
      entry.update(() => const NativeRunState(routeTemplate: '/pending'));
      entry.setForeground(false);
      var json = engineJson('run-current', 'e1');
      expect(json['foreground'], isFalse);
      expect(json['routeTemplate'], '/pending');

      entry.markDelivering();
      json = engineJson('run-current', 'e1');
      expect(json['delivers'], isTrue);
    });
  });

  test('the engine file stays under 16 KB by dropping the oldest crumbs', () {
    final entry = ledger()..recordStart();
    entry
      ..update(
        () => NativeRunState(
          breadcrumbs: [for (var i = 0; i < 50; i++) _crumb(i)],
        ),
      )
      ..flush();
    final file = File('${root.path}/runs/run-current/engine-e1.json');
    final json = engineJson('run-current', 'e1');
    final crumbs = json['breadcrumbs']! as List;

    expect(file.lengthSync(), lessThanOrEqualTo(RunLedger.maxEngineFileBytes));
    expect(crumbs.length, lessThan(50));
    expect((crumbs.last as Map)['action'], 'tap.button_49');
    expect(json['breadcrumbDrops'], {
      'detailsDropped': 0,
      'stepsDropped': 50 - crumbs.length,
    });
  });

  test('what the client left out of the trail is kept with it, and read '
      'back', () {
    final entry = ledger()..recordStart();
    entry
      ..update(
        () => NativeRunState(
          breadcrumbs: [_crumb(1)],
          breadcrumbDrops: const BreadcrumbDrops(
            detailsDropped: 2,
            stepsDropped: 1,
          ),
        ),
      )
      ..flush();

    expect(engineJson('run-current', 'e1')['breadcrumbDrops'], {
      'detailsDropped': 2,
      'stepsDropped': 1,
    });
    writeRun('run-current', startedAtMs: 1000);
    final engine = readRunLedger(
      root,
      currentRunId: 'run-current',
      includeDebugBuilds: false,
    ).single.engines.single;
    expect(
      engine.breadcrumbDrops,
      const BreadcrumbDrops(detailsDropped: 2, stepsDropped: 1),
    );
  });

  test('the app\'s diagnostics are kept with the run and read back, and leave '
      'the trail its room', () {
    writeRun('run-current', startedAtMs: 1000);
    final entry = ledger()..recordStart();
    expect(engineJson('run-current', 'e1'), isNot(contains('diagnostics')));
    // 10 KiB of steps and 4 KiB of groups, what the client gives at most.
    final steps = <TypedBreadcrumb>[];
    while (TypedBreadcrumb.trailBytes([...steps, _crumb(steps.length)]) <=
        RunTrail.maxBytes) {
      steps.add(_crumb(steps.length));
    }
    final groups = {
      'a': {for (var i = 0; i < 32; i++) 'k$i': 'v' * 55},
      'b': {for (var i = 0; i < 31; i++) 'k$i': 'v' * 55},
    };
    expect(
      jsonEncode(groups).length,
      inInclusiveRange(4000, CrashEvent.maxDiagnosticsBytes),
    );
    entry
      ..update(() => NativeRunState(breadcrumbs: steps, diagnostics: groups))
      ..flush();

    final file = File('${root.path}/runs/run-current/engine-e1.json');
    expect(file.lengthSync(), lessThanOrEqualTo(RunLedger.maxEngineFileBytes));
    final engine = readRunLedger(
      root,
      currentRunId: 'x',
      includeDebugBuilds: false,
    ).single.engines.single;
    expect(engine.diagnostics, groups);
    expect(engine.breadcrumbs, hasLength(steps.length));
    expect(engine.breadcrumbDrops.isEmpty, isTrue);
  });

  test('diagnostics that do not read cost only themselves', () {
    writeRun('run-old', startedAtMs: 1000);
    (ledger(runId: 'run-old')..recordStart())
      ..update(() => NativeRunState(breadcrumbs: [_crumb(1)]))
      ..flush();
    final file = File('${root.path}/runs/run-old/engine-e1.json');
    final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
    for (final (value, expected) in [
      (null, const <String, Object?>{}),
      ('text', const <String, Object?>{}),
      ([1], const <String, Object?>{}),
      (
        {
          'sync': {'pending': 1},
          'list': [1],
          'none': null,
        },
        const {
          'sync': {'pending': 1},
        },
      ),
    ]) {
      file.writeAsStringSync(jsonEncode({...json, 'diagnostics': value}));
      final engine = readRunLedger(
        root,
        currentRunId: 'x',
        includeDebugBuilds: false,
      ).single.engines.single;
      expect(engine.diagnostics, expected, reason: '$value');
      expect(engine.breadcrumbs, hasLength(1), reason: '$value');
    }
  });

  test('regulatedStrict never persists a trail or diagnostics', () {
    final entry = ledger(profile: CrashPrivacyProfile.regulatedStrict)
      ..recordStart();
    entry
      ..update(
        () => NativeRunState(
          routeTemplate: '/home',
          breadcrumbs: [_crumb(1)],
          diagnostics: const {
            'sync': {'pending': 1},
          },
        ),
      )
      ..flush();

    final json = engineJson('run-current', 'e1');
    expect(json['breadcrumbs'], isEmpty);
    expect(json, isNot(contains('breadcrumbDrops')));
    expect(json, isNot(contains('diagnostics')));
    expect(json['routeTemplate'], '/home');
  });

  test('the reader returns every run, ordered, with engines and flags', () {
    writeRun('run-old', startedAtMs: 1000, debugBuild: true, appBuild: '139');
    writeRun('run-current', startedAtMs: 2000);
    ledger(runId: 'run-old').recordStart(foreground: false);
    ledger()
      ..recordStart()
      ..markDelivering();

    final runs = ledger().readRuns(includeDebugBuilds: false);
    expect(runs.map((run) => run.runId), ['run-old', 'run-current']);
    expect(runs.first.reportable, isFalse);
    expect(runs.first.isCurrent, isFalse);
    expect(runs.first.appBuild, '139');
    expect(runs.first.engines.single.foreground, isFalse);
    expect(runs.last.isCurrent, isTrue);
    expect(runs.last.reportable, isTrue);
    expect(runs.last.engines.single.delivers, isTrue);
    expect(
      runs.last.startedAt,
      DateTime.fromMillisecondsSinceEpoch(2000, isUtc: true),
    );

    expect(
      ledger().readRuns(includeDebugBuilds: true).first.reportable,
      isTrue,
    );
  });

  test('unreadable ledger files are skipped, not fatal', () {
    writeRun('run-good', startedAtMs: 1000);
    Directory('${root.path}/runs/run-no-json').createSync(recursive: true);
    File('${root.path}/runs/run-garbage/run.json')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('{not json');
    File('${root.path}/runs/run-good/engine-bad.json').writeAsStringSync('[]');
    File('${root.path}/runs/run-good/engine-worse.json').writeAsStringSync(
      jsonEncode({
        'version': 1,
        'sessionId': 's',
        'app': {'name': 1},
      }),
    );
    ledger(runId: 'run-good').recordStart();
    // A crumb that no longer reads or that the protocol refuses, such as an
    // action outside its pattern, costs only itself.
    final file = File('${root.path}/runs/run-good/engine-e1.json');
    final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
    json['breadcrumbs'] = [
      _crumb(1).toJson(),
      {'at': 'yesterday', 'message': 'm'},
      {..._crumb(2).toJson(), 'action': 'Route.Push'},
      // As noticebird 0.7.0 wrote a crumb, before protocol v2 of a
      // breadcrumb.
      {
        'occurredAt': '2026-09-25T08:00:03.000Z',
        'category': 'ui',
        'action': 'tap.button_3',
        'level': 'info',
      },
    ];
    file.writeAsStringSync(jsonEncode(json));

    final runs = readRunLedger(
      root,
      currentRunId: 'x',
      includeDebugBuilds: false,
    );
    expect(runs.single.runId, 'run-good');
    expect(
      runs.single.engines.single.breadcrumbs.single.action,
      'tap.button_1',
    );
    expect(
      runs.single.engines.single.breadcrumbDrops,
      const BreadcrumbDrops(stepsDropped: 3),
      reason: 'a crumb that does not read is a step left out',
    );
  });

  test('a ledger noticebird 0.7.0 wrote reads as its run with an empty '
      'trail, and the engine file keeps version 1', () {
    writeRun('run-old', startedAtMs: 1000);
    // An engine file as 0.7.0 wrote it: crumbs of the shape before
    // protocol v2 of a breadcrumb.
    File('${root.path}/runs/run-old/engine-e0.json').writeAsStringSync(
      jsonEncode({
        'version': 1,
        'sessionId': 'run_0000000000000000',
        'app': _app.toJson(),
        'platform': _platform.toJson(),
        'delivers': true,
        'routeTemplate': '/home',
        'breadcrumbs': [
          {
            'occurredAt': '2026-09-25T08:00:00.000Z',
            'category': 'navigation',
            'action': 'route.push',
            'level': 'info',
            'data': {'component': '/home'},
          },
        ],
        'updatedAtMs': 1000,
      }),
    );

    final engine = readRunLedger(
      root,
      currentRunId: 'x',
      includeDebugBuilds: false,
    ).single.engines.single;
    expect(engine.sessionId, 'run_0000000000000000');
    expect(engine.routeTemplate, '/home');
    expect(engine.breadcrumbs, isEmpty);
    expect(engine.breadcrumbDrops, const BreadcrumbDrops(stepsDropped: 1));

    ledger()
      ..recordStart()
      ..update(() => NativeRunState(breadcrumbs: [_crumb(1)]))
      ..flush();
    final written = engineJson('run-current', 'e1');
    expect(written['version'], 1);
    expect(written['breadcrumbs'], [_crumb(1).toJson()]);
  });

  test('an engine file noticebird_native 0.10.1 wrote keeps its trail and '
      'says when the run last lived', () {
    writeRun('run-old', startedAtMs: 1790323200000);
    File('${root.path}/runs/run-old/engine-e0.json').writeAsStringSync(
      '{"version":1,"sessionId":"run_0000000000000000",'
      '"app":{"name":"test-app","version":"1.4.0","build":"140",'
      '"release":"test-app@1.4.0+140"},'
      '"platform":{"name":"ios","osVersion":"26.5.2",'
      '"deviceClass":"mobile"},"delivers":true,"routeTemplate":"/home",'
      '"foreground":true,"breadcrumbs":[{"at":"2026-09-25T08:39:59.000Z",'
      '"message":"Opened page","action":"route.push",'
      '"category":"navigation","details":{"route":"/home"}}],'
      '"breadcrumbDrops":{"detailsDropped":1,"stepsDropped":0},'
      '"updatedAtMs":1790325600000}',
    );

    final run = readRunLedger(
      root,
      currentRunId: 'x',
      includeDebugBuilds: false,
    ).single;
    expect(run.engines.single.breadcrumbs.single.action, 'route.push');
    expect(run.engines.single.diagnostics, isEmpty);
    expect(run.engines.single.updatedAt, DateTime.utc(2026, 9, 25, 8, 40));
    expect(run.lastAliveAt, DateTime.utc(2026, 9, 25, 8, 40));
  });

  test('the hang watch\'s sign of life counts, and one that does not read '
      'costs only itself', () {
    writeRun('run-old', startedAtMs: 1000);
    ledger(runId: 'run-old').recordStart();
    final file = File('${root.path}/runs/run-old/alive.json');
    NativeRecordedRun read() => readRunLedger(
      root,
      currentRunId: 'x',
      includeDebugBuilds: false,
    ).single;
    final written = read().lastAliveAt;

    final alive = DateTime.utc(2026, 9, 25, 9, 30);
    file.writeAsStringSync(
      '{"version":1,"aliveAtMs":${alive.millisecondsSinceEpoch}}',
    );
    expect(read().aliveAt, alive);
    expect(read().lastAliveAt, alive);

    for (final text in [
      '{"version":1,"alive',
      '[]',
      '{"version":2,"aliveAtMs":1790325600000}',
      '{"version":1}',
      '{"version":1,"aliveAtMs":-1}',
      '{"version":1,"aliveAtMs":9007199254740992}',
    ]) {
      file.writeAsStringSync(text);
      expect(read().aliveAt, isNull, reason: text);
      expect(read().lastAliveAt, written, reason: text);
    }
  });

  test('the engine file keeps when the engine started, whatever is written '
      'after', () {
    writeRun('run-old', startedAtMs: 1000);
    final startedAt = DateTime.utc(2026, 9, 25, 9);
    var now = startedAt;
    final entry = ledger(runId: 'run-old', clock: () => now)..recordStart();
    now = now.add(const Duration(minutes: 5));
    entry.markDelivering();
    NativeEngineRecord read() => readRunLedger(
      root,
      currentRunId: 'x',
      includeDebugBuilds: false,
    ).single.engines.single;
    expect(read().startedAt, startedAt);
    expect(read().updatedAt, now);

    final file = File('${root.path}/runs/run-old/engine-e1.json');
    final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
    for (final written in [
      {...json}..remove('startedAtMs'),
      {...json, 'startedAtMs': -1},
    ]) {
      file.writeAsStringSync(jsonEncode(written));
      expect(read().startedAt, isNull);
      expect(read().updatedAt, now);
    }
  });

  test('an updatedAtMs that is no time costs only itself', () {
    writeRun('run-old', startedAtMs: 1000);
    ledger(runId: 'run-old').recordStart();
    final file = File('${root.path}/runs/run-old/engine-e1.json');
    final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
    for (final value in [null, '1790325600000', 1.5, -1, 9007199254740992]) {
      file.writeAsStringSync(jsonEncode({...json, 'updatedAtMs': value}));
      final run = readRunLedger(
        root,
        currentRunId: 'x',
        includeDebugBuilds: false,
      ).single;
      expect(run.engines.single.updatedAt, isNull, reason: '$value');
      expect(run.lastAliveAt, run.startedAt, reason: '$value');
    }
  });

  test('no ledger directory yet reads as no runs', () {
    expect(
      readRunLedger(root, currentRunId: 'x', includeDebugBuilds: false),
      isEmpty,
    );
  });
}
