import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:noticebird/feedback.dart';
import 'package:noticebird/noticebird.dart';
import 'package:noticebird_native/noticebird_native.dart';
import 'package:noticebird_native/src/native_crash_capture.dart'
    show
        nativeCrashCaptureWithPlatform,
        nativeEventChannelName,
        nativeMethodChannelName;
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_native.dart';

const _methods = MethodChannel('test/noticebird_native');
const _arrivals = EventChannel('test/noticebird_native/arrivals');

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

Map<String, Object?> _nativeRecord(
  String id, {
  int occurredAtMs = 1790325677000,
}) => {
  'recordVersion': 1,
  'recordId': id * 64,
  'kind': 'crash',
  'source': 'metricKit',
  'occurredAtMs': occurredAtMs,
  'machException': 'EXC_BAD_ACCESS',
  'signal': 'SIGBUS',
  'code': '0x32',
  'images': [
    {
      'name': 'Flutter',
      'debugId': '4c4c44e555553144a13dcc7994841aac',
      'arch': 'arm64',
      'inApp': true,
    },
  ],
  'frames': [
    <String, Object?>{},
    {'image': 0, 'offset': 10481952},
  ],
  'appVersion': '1.3.0',
  'appBuild': '130',
};

final class _RecordingTransport implements CrashTransport {
  final events = <Map<String, dynamic>>[];

  @override
  Future<void> send(String eventJson) async {
    events.add(jsonDecode(eventJson) as Map<String, dynamic>);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late FakeNative native;

  NativeRunInfo run({
    CrashPrivacyProfile profile = CrashPrivacyProfile.privacyDefault,
  }) => NativeRunInfo(
    sessionId: 'run_0000000000000001',
    app: _app,
    platform: _platform,
    privacyProfile: profile,
  );

  NativeCrashCapture capture({
    bool supported = true,
    bool debugBuild = false,
    bool includeDebugBuilds = false,
    bool hangs = true,
    bool diskWrites = false,
    bool Function()? bindingReady,
    DateTime Function()? clock,
  }) => nativeCrashCaptureWithPlatform(
    methods: _methods,
    arrivals: _arrivals,
    supported: supported,
    debugBuild: debugBuild,
    includeDebugBuilds: includeDebugBuilds,
    hangs: hangs,
    diskWrites: diskWrites,
    clock: clock ?? () => DateTime.utc(2026, 9, 25, 12),
    bindingReady: bindingReady,
  );

  setUp(() {
    root = Directory.systemTemp.createTempSync('crash-native-capture-');
    native = FakeNative(root)..install(_methods, _arrivals);
  });

  tearDown(() => root.deleteSync(recursive: true));

  test('the capture an app makes speaks on the native contract\'s '
      'channels', () async {
    // The names the Swift and Kotlin sides answer on.
    expect(nativeMethodChannelName, 'noticebird_native');
    expect(nativeEventChannelName, 'noticebird_native/arrivals');
    const contract = MethodChannel('noticebird_native');
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(contract, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(contract, null));
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final collector = NativeCrashCapture();
    debugDefaultTargetPlatformOverride = null;

    await collector.start(run());

    expect(calls.map((call) => call.method), ['start']);
    // What an app gets that names no option.
    expect(calls.single.arguments, {
      'engineId': matches(RegExp(r'^[0-9a-f]{16}$')),
      'strict': false,
      'hangs': true,
      'diskWrites': false,
    });
  });

  test(
    'start sends the options and records this engine in the ledger',
    () async {
      final collector = capture(hangs: false, diskWrites: true);
      await collector.start(run(profile: CrashPrivacyProfile.regulatedStrict));

      final start = native.calls.single;
      expect(start.method, 'start');
      expect(start.arguments, {
        'engineId': isA<String>(),
        'strict': true,
        'hangs': false,
        'diskWrites': true,
      });
      final engines = Directory('${root.path}/runs/${'a' * 32}')
          .listSync()
          .whereType<File>()
          .where((file) => file.path.contains('engine-'));
      expect(engines, hasLength(1));
      expect(
        engines.single.uri.pathSegments.last,
        'engine-${(start.arguments as Map)['engineId']}.json',
      );
      final json = jsonDecode(engines.single.readAsStringSync()) as Map;
      expect(json['sessionId'], 'run_0000000000000001');
    },
  );

  test(
    'start waits for the binding a client built before runApp lacks',
    () async {
      var polls = 0;
      final collector = capture(bindingReady: () => ++polls > 3);
      await collector.start(run());

      expect(polls, 4);
      expect(native.calls.single.method, 'start');
    },
  );

  test('start gives up when no binding ever appears', () {
    fakeAsync((async) {
      var now = DateTime.utc(2026, 9, 25, 12);
      final collector = capture(bindingReady: () => false, clock: () => now);
      var done = false;
      collector.start(run()).then((_) => done = true);
      for (var tick = 0; tick < 250 && !done; tick++) {
        now = now.add(const Duration(milliseconds: 50));
        async.elapse(const Duration(milliseconds: 50));
      }

      expect(done, isTrue);
      expect(native.calls, isEmpty);
    });
  });

  test('a second start of the same capture is a no-op', () async {
    final collector = capture();
    await collector.start(run());
    await collector.start(run());
    expect(native.calls.where((call) => call.method == 'start'), hasLength(1));
  });

  /// The engine files of the current run, as they are now.
  List<Map<String, dynamic>> engineFiles() => [
    for (final file in Directory(
      '${root.path}/runs/${FakeNative.currentRunId}',
    ).listSync().whereType<File>())
      if (file.uri.pathSegments.last.startsWith('engine-'))
        jsonDecode(file.readAsStringSync()) as Map<String, dynamic>,
  ];

  test('stop writes what was pending, then no more, and ends the watch for '
      'this engine alone', () async {
    final other = capture();
    final collector = capture();
    await other.start(run());
    await collector.start(run());
    await collector.claimed().first;
    collector
      ..update(() => const NativeRunState(routeTemplate: '/last'))
      ..update(() => const NativeRunState(routeTemplate: '/pending'));
    expect(native.watchedFor, hasLength(2));

    await collector.stop();

    expect(native.watchedFor, hasLength(1));
    Map<String, dynamic> stopped() =>
        engineFiles().singleWhere((engine) => engine['delivers'] == true);
    final atStop = stopped();
    expect(atStop['routeTemplate'], '/pending');
    collector.update(() => const NativeRunState(routeTemplate: '/after'));
    TestWidgetsFlutterBinding.instance
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
      ..handleAppLifecycleStateChanged(AppLifecycleState.paused);
    addTearDown(TestWidgetsFlutterBinding.instance.resetInternalState);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(stopped(), atStop);

    await other.stop();
    expect(native.watchedFor, isEmpty);
    expect(native.calls.map((call) => call.method), isNot(contains('disable')));
  });

  test('a stop while the start is still under way holds', () async {
    var ready = false;
    final waiting = capture(bindingReady: () => ready);
    final started = waiting.start(run());
    await waiting.stop();
    ready = true;
    await started;
    expect(native.calls.map((call) => call.method), isNot(contains('start')));

    final asking = capture();
    native.startAnswers = Completer<void>();
    final asked = asking.start(run());
    await pumpEventQueue();
    expect(native.watchedFor, hasLength(1));
    await asking.stop();
    native.startAnswers!.complete();
    await asked;
    expect(native.watchedFor, isEmpty);
    expect(engineFiles(), isEmpty);
  });

  test('a start after a stop captures again', () async {
    final collector = capture();
    await collector.start(run());
    final stopping = collector.stop();
    await collector.start(run());
    await stopping;
    collector.update(() => const NativeRunState(routeTemplate: '/again'));
    await Future<void>.delayed(const Duration(milliseconds: 600));

    expect(native.watchedFor, hasLength(1));
    // The first client's record stays: a hang of its time is still its.
    expect(
      engineFiles().map((engine) => engine['routeTemplate']),
      unorderedEquals([null, '/again']),
    );
  });

  test('on the web and desktop nothing crosses the channel', () async {
    final collector = capture(supported: false);
    await collector.start(run());
    collector.update(() => const NativeRunState(routeTemplate: '/x'));
    final batches = await collector.claimed().toList();
    await collector.stop();

    expect(native.calls, isEmpty);
    expect(batches.single.records, isEmpty);
  });

  test('a debug build still starts, but never delivers', () async {
    native.inbox.add(_nativeRecord('1'));
    final collector = capture(debugBuild: true);
    await collector.start(run());
    final batches = await collector.claimed().toList();

    expect(native.calls.map((call) => call.method), ['start']);
    expect(batches.single.records, isEmpty);
  });

  test('a debug build delivers when the host opts in', () async {
    native.inbox.add(_nativeRecord('1'));
    final collector = capture(debugBuild: true, includeDebugBuilds: true);
    await collector.start(run());
    final batch = await collector.claimed().first;
    expect(batch.records.single.recordId, '1' * 64);
  });

  test(
    'claims decode records, attach the ledger and mark the engine',
    () async {
      native.writeRun('b' * 32, 1790323200000);
      native.inbox.addAll([_nativeRecord('1'), _nativeRecord('2')]);
      final collector = capture();
      await collector.start(run());

      final batch = await collector.claimed(max: 1).first;

      expect(native.calls[1].arguments, {'max': 1});
      expect(batch.records.single.recordId, '1' * 64);
      expect(
        batch.runs.map((run) => run.runId),
        containsAll(['b' * 32, 'a' * 32]),
      );
      expect(
        batch.runs.singleWhere((run) => run.isCurrent).engines.single.delivers,
        isTrue,
      );
    },
  );

  test(
    'an undecodable record is settled away, a hopeless one skipped',
    () async {
      native.claimReply = [
        {..._nativeRecord('1'), 'threads': <Object?>[]},
        'garbage',
        _nativeRecord('3'),
      ];
      final collector = capture();
      await collector.start(run());

      final batch = await collector.claimed().first;

      expect(batch.records.single.recordId, '3' * 64);
      expect(native.settled, [('1' * 64, true)]);
    },
  );

  test('a malformed or failing claim reply is an empty batch', () async {
    final collector = capture();
    await collector.start(run());
    native.claimReply = {'not': 'a list'};
    expect((await collector.claimed().first).records, isEmpty);

    final second = capture();
    native
      ..claimReply = null
      ..throwOnClaim = true;
    await second.start(run());
    expect((await second.claimed().first).records, isEmpty);
  });

  test('a failing start leaves the capture inert', () async {
    native.failStart = true;
    final collector = capture();
    await collector.start(run());
    collector.update(() => const NativeRunState(routeTemplate: '/x'));
    final batches = await collector.claimed().toList();
    expect(batches.single.records, isEmpty);
    expect(root.listSync(), isEmpty);
  });

  test(
    'a report arriving later is claimed and delivered as a new batch',
    () async {
      final collector = capture();
      await collector.start(run());
      final batches = <NativeCrashBatch>[];
      final subscription = collector.claimed().listen(batches.add);
      await pumpEventQueue();
      expect(batches.single.records, isEmpty);

      native.inbox.add(_nativeRecord('4'));
      native.arrivalSink!.success(1);
      await pumpEventQueue();

      expect(batches, hasLength(2));
      expect(batches.last.records.single.recordId, '4' * 64);
      await subscription.cancel();
    },
  );

  test('settle passes the outcome through', () async {
    final collector = capture();
    await collector.start(run());
    await collector.settle('9' * 64, delivered: false);
    expect(native.settled, [('9' * 64, false)]);
  });

  /// The engine file of the crashed run, with [breadcrumbs] as they were
  /// written.
  Map<String, Object?> crashedEngine(List<Object?> breadcrumbs) => {
    'version': 1,
    'sessionId': 'run_crashedsession0001',
    'app': const AppMetadata(
      name: 'test-app',
      version: '1.3.0',
      build: '130',
      release: 'test-app@1.3.0+130',
    ).toJson(),
    'platform': _platform.toJson(),
    'delivers': true,
    'routeTemplate': '/lists/:listId',
    'foreground': true,
    'breadcrumbs': breadcrumbs,
    'updatedAtMs': 1790325600000,
  };

  Future<Map<String, dynamic>> deliveredEvent() async {
    native.inbox.add(_nativeRecord('5'));
    final transport = _RecordingTransport();
    final client = NoticebirdClient(
      config: NoticebirdConfig(
        privacyProfile: CrashPrivacyProfile.privacyDefault,
        app: _app,
        platform: _platform,
        sessionIdFactory: () => 'run_currentsession0001',
        nativeCrashes: capture(),
      ),
      transport: transport,
    );

    final results = await client.reportNativeCrashes();

    expect(results.map((result) => result.outcome), [CaptureOutcome.sent]);
    expect(native.settled, [('5' * 64, true)]);
    final event = transport.events.single;
    expect(event['sessionId'], 'run_crashedsession0001');
    expect(event['app']['release'], 'test-app@1.3.0+130');
    expect(event['exception']['type'], 'EXC_BAD_ACCESS/SIGBUS');
    expect(event['routeTemplate'], '/lists/:listId');
    expect(event['native']['frames'], hasLength(2));
    return event;
  }

  test(
    'end to end: a native report becomes one event of the crashed run',
    () async {
      native.writeRun(
        'b' * 32,
        1790323200000,
        engines: [
          crashedEngine([
            TypedBreadcrumb(
              at: DateTime.utc(2026, 9, 25, 8, 40),
              message: 'Opened page',
              action: 'route.push',
              category: 'navigation',
            ).toJson(),
          ]),
        ],
      );

      final event = await deliveredEvent();

      expect(event['native']['lastAliveAt'], '2026-09-25T08:40:00.000Z');
      expect(event['native']['occurredAtEstimated'], isTrue);
      expect(event['breadcrumbs'], [
        {
          'at': '2026-09-25T08:40:00.000Z',
          'message': 'Opened page',
          'action': 'route.push',
          'category': 'navigation',
        },
      ]);
    },
  );

  test('end to end: the app is asked for its groups once per write of the '
      'ledger, and the crash of that run carries the last ones', () async {
    var asked = 0;
    NoticebirdClient client(CrashTransport transport) => NoticebirdClient(
      config: NoticebirdConfig(
        privacyProfile: CrashPrivacyProfile.privacyDefault,
        app: _app,
        platform: _platform,
        sessionIdFactory: () => 'run_0000000000000001',
        nativeCrashes: capture(),
        nativeCrashDiagnostics: true,
        feedback: FeedbackConfig(
          contextDiagnostics: () => {
            'sync': {'asked': ++asked, 'note': 'in words'},
          },
        ),
      ),
      transport: transport,
    );
    final engine = client(_RecordingTransport());
    await pumpEventQueue();
    expect(asked, 0, reason: 'the start\'s own write asks nothing');

    for (var burst = 1; burst <= 2; burst++) {
      for (var step = 0; step < 200; step++) {
        engine.addBreadcrumb('Step $step');
      }
      expect(asked, burst - 1, reason: 'a step does not wait for the app');
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(asked, burst);
    }

    // The next start: this run is an earlier one now.
    native
      ..endCurrentRunAs('b' * 32, startedAtMs: 1790323200000)
      ..inbox.add(_nativeRecord('5'));
    final transport = _RecordingTransport();
    await client(transport).reportNativeCrashes();

    expect(transport.events.single['breadcrumbs'], hasLength(50));
    expect(transport.events.single['diagnostics'], {
      'sync': {'asked': 2},
      'noticebird': {'dropped_values': 1},
    });
  });

  test('a run noticebird 0.7.0 recorded, its trail of the shape before '
      'protocol v2 of a breadcrumb, still reports its crash, with an empty '
      'trail, the step it lost counted', () async {
    native.writeRun(
      'b' * 32,
      1790323200000,
      engines: [
        crashedEngine([
          {
            'occurredAt': '2026-09-25T08:40:00.000Z',
            'category': 'navigation',
            'action': 'route.push',
            'level': 'info',
            'data': {'component': '/lists/:listId'},
          },
        ]),
      ],
    );

    final event = await deliveredEvent();

    expect(event, isNot(contains('breadcrumbs')));
    expect(event['breadcrumbDrops'], {'detailsDropped': 0, 'stepsDropped': 1});
  });
}
