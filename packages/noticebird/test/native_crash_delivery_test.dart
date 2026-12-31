import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:noticebird/feedback.dart';
import 'package:noticebird/noticebird.dart';
import 'package:noticebird/src/protocol/native_crash_event.dart';
import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';

import 'support/privacy_matches.dart';

const _app = AppMetadata(
  name: 'test-app',
  version: '1.4.0',
  build: '140',
  release: 'test-app@1.4.0+140',
);
const _crashedApp = AppMetadata(
  name: 'test-app',
  version: '1.3.0',
  build: '130',
  release: 'test-app@1.3.0+130',
);
const _platform = PlatformMetadata(
  platform: CrashPlatform.ios,
  osVersion: '26.5.2',
  deviceClass: 'mobile',
);
const _crashedPlatform = PlatformMetadata(
  platform: CrashPlatform.ios,
  osVersion: '26.4',
  deviceClass: 'mobile',
);

final _t0 = DateTime.utc(2026, 9, 25, 8);

TypedBreadcrumb _crumb(
  String action, {
  int minute = 0,
  String message = 'Opened page',
}) => TypedBreadcrumb(
  at: _t0.add(Duration(minutes: minute)),
  message: message,
  action: action,
  category: 'navigation',
);

NativeCrashRecord _record({
  String recordId =
      'aaaa0000000000000000000000000000000000000000000000000000000000aa',
  NativeCrashKind kind = NativeCrashKind.crash,
  NativeReportSource source = NativeReportSource.metricKit,
  DateTime? occurredAt,
  String? machException = 'EXC_BAD_ACCESS',
  String? signal = 'SIGBUS',
  String? code = '0x32',
  String? terminationCode,
  NativeTermination? termination,
  String? exceptionClass,
  String? exceptionMessage,
  int? durationMs,
  int? bytesWritten,
  List<NativeImage> images = const [
    NativeImage(
      name: 'Flutter',
      inApp: true,
      debugId: '4c4c44e555553144a13dcc7994841aac',
      arch: NativeArch.arm64,
    ),
  ],
  List<NativeFrame> frames = const [
    NativeFrame.unknown(),
    NativeFrame.inImage(0, 10481952),
  ],
  String? runId,
  int? pid,
  String? appVersion = '1.3.0',
  String? appBuild = '130',
  bool? foreground,
  NativeMainThreadHang? mainThreadHang,
}) => NativeCrashRecord(
  recordId: recordId,
  kind: kind,
  source: source,
  occurredAt: occurredAt ?? _t0.add(const Duration(minutes: 30)),
  machException: machException,
  signal: signal,
  code: code,
  terminationCode: terminationCode,
  termination: termination,
  exceptionClass: exceptionClass,
  exceptionMessage: exceptionMessage,
  durationMs: durationMs,
  bytesWritten: bytesWritten,
  images: images,
  frames: frames,
  runId: runId,
  pid: pid,
  appVersion: appVersion,
  appBuild: appBuild,
  foreground: foreground,
  mainThreadHang: mainThreadHang,
);

/// [buildNativeCrashEvent]'s event for [record], after the test fails
/// unless the event is one the client can write: the builder leaves the
/// check to the client's writer.
CrashEvent? _build(
  NativeCrashRecord record,
  List<NativeRecordedRun> runs, {
  required CrashPrivacyProfile privacyProfile,
  bool withDiagnostics = false,
}) {
  final event = buildNativeCrashEvent(
    record,
    runs,
    privacyProfile: privacyProfile,
    withDiagnostics: withDiagnostics,
  );
  event?.toCanonicalJson();
  return event;
}

/// The ledger of a crashed run (headless and UI engine) and the current run.
List<NativeRecordedRun> _ledger({
  bool crashedRunHasEngines = true,
  String crashedVersion = '1.3.0',
  String crashedBuild = '130',
  String uiRoute = '/lists/:listId',
  List<TypedBreadcrumb>? uiTrail,
  BreadcrumbDrops uiDrops = const BreadcrumbDrops(),
  Map<String, Map<String, Object?>> uiDiagnostics = const {},
  DateTime? headlessUpdatedAt,
  DateTime? uiUpdatedAt,
}) => [
  NativeRecordedRun(
    runId: 'run-crashed',
    startedAt: _t0,
    pid: 411,
    appVersion: crashedVersion,
    appBuild: crashedBuild,
    engines: crashedRunHasEngines
        ? [
            NativeEngineRecord(
              sessionId: 'headless_session_000001',
              app: _crashedApp,
              platform: _crashedPlatform,
              routeTemplate: '/background',
              foreground: false,
              breadcrumbs: [_crumb('work.start')],
              updatedAt: headlessUpdatedAt,
            ),
            NativeEngineRecord(
              sessionId: 'ui_session_0000000001',
              app: _crashedApp,
              platform: _crashedPlatform,
              delivers: true,
              routeTemplate: uiRoute,
              foreground: true,
              breadcrumbs:
                  uiTrail ??
                  [_crumb('route.push'), _crumb('list.open', minute: 1)],
              breadcrumbDrops: uiDrops,
              diagnostics: uiDiagnostics,
              updatedAt: uiUpdatedAt,
            ),
          ]
        : const [],
  ),
  NativeRecordedRun(
    runId: 'run-current',
    startedAt: _t0.add(const Duration(hours: 2)),
    pid: 512,
    appVersion: '1.4.0',
    appBuild: '140',
    isCurrent: true,
    engines: const [
      NativeEngineRecord(
        sessionId: 'current_session_000001',
        app: _app,
        platform: _platform,
        delivers: true,
      ),
    ],
  ),
];

/// An earlier run of the crashed build, with one engine that last wrote at
/// [updatedAt] and whose session is `session_of_` and [runId].
NativeRecordedRun _earlierRun(
  String runId, {
  required DateTime startedAt,
  int? pid,
  DateTime? updatedAt,
}) => NativeRecordedRun(
  runId: runId,
  startedAt: startedAt,
  pid: pid,
  appVersion: '1.3.0',
  appBuild: '130',
  engines: [
    NativeEngineRecord(
      sessionId: 'session_of_$runId',
      app: _crashedApp,
      platform: _crashedPlatform,
      delivers: true,
      breadcrumbs: [_crumb('route.push')],
      updatedAt: updatedAt,
    ),
  ],
);

final class _FakeCollector implements NativeCrashCollector {
  _FakeCollector({this.batches = const []});

  final List<NativeCrashBatch> batches;
  final starts = <NativeRunInfo>[];
  final updates = <NativeRunState>[];
  final settled = <(String, bool)>[];
  final arrivals = StreamController<NativeCrashBatch>();
  var claims = 0;
  int? lastMax;
  Future<void> Function()? onStart;
  Object? throwOnClaim;
  Object? throwOnSettle;
  Object? throwOnUpdate;
  Object? throwOnStop;

  @override
  Future<void> start(NativeRunInfo run) async {
    starts.add(run);
    await onStart?.call();
  }

  @override
  void update(NativeRunState Function() state) {
    if (throwOnUpdate != null) throw throwOnUpdate!;
    updates.add(state());
  }

  @override
  Stream<NativeCrashBatch> claimed({int max = 10}) {
    claims++;
    lastMax = max;
    if (throwOnClaim != null) throw throwOnClaim!;
    return _claimed();
  }

  Stream<NativeCrashBatch> _claimed() async* {
    yield* Stream.fromIterable(batches);
    yield* arrivals.stream;
  }

  @override
  Future<void> settle(String recordId, {required bool delivered}) async {
    settled.add((recordId, delivered));
    if (throwOnSettle != null) throw throwOnSettle!;
  }

  @override
  Future<void> stop() async {
    if (throwOnStop != null) throw throwOnStop!;
  }
}

final class _RecordingTransport implements CrashTransport {
  /// Every body the client tried to send, delivered or not.
  final canonical = <String>[];
  final events = <Map<String, dynamic>>[];
  Object? failure;

  @override
  Future<void> send(String eventJson) async {
    canonical.add(eventJson);
    if (failure != null) throw failure!;
    events.add(jsonDecode(eventJson) as Map<String, dynamic>);
  }
}

/// [privacyMatches] of [event] as the wire carries it.
List<String> _privacyMatches(CrashEvent event) =>
    privacyMatches(jsonDecode(event.toCanonicalJson()) as Map<String, dynamic>);

void main() {
  late _RecordingTransport transport;

  NoticebirdClient client(
    NativeCrashCollector? collector, {
    CrashPrivacyProfile profile = CrashPrivacyProfile.privacyDefault,
    bool Function(Object error)? shouldCapture,
    Duration deduplicationWindow = const Duration(minutes: 1),
    int maxPendingEvents = 10,
    CrashTransport? via,
    bool nativeCrashDiagnostics = false,
    Map<String, Map<String, Object?>> Function()? contextDiagnostics,
  }) => NoticebirdClient(
    config: NoticebirdConfig(
      privacyProfile: profile,
      app: _app,
      platform: _platform,
      sessionIdFactory: () => 'current_session_000001',
      nativeCrashes: collector,
      nativeCrashDiagnostics: nativeCrashDiagnostics,
      feedback: FeedbackConfig(contextDiagnostics: contextDiagnostics),
      shouldCapture: shouldCapture,
      deduplicationWindow: deduplicationWindow,
      maxPendingEvents: maxPendingEvents,
    ),
    transport: via ?? transport,
    clock: () => DateTime.utc(2026, 9, 25, 12),
  );

  setUp(() {
    transport = _RecordingTransport();
  });

  group('event per kind', () {
    final cases = <NativeCrashRecord, (CrashSeverity, bool, String, String)>{
      _record(): (
        CrashSeverity.fatal,
        false,
        'EXC_BAD_ACCESS/SIGBUS',
        'EXC_BAD_ACCESS (SIGBUS) code 0x32',
      ),
      _record(
        source: NativeReportSource.exitInfo,
        machException: null,
        signal: 'SIGSEGV',
        code: '0x1',
      ): (
        CrashSeverity.fatal,
        false,
        'SIGSEGV',
        'SIGSEGV code 0x1',
      ),
      _record(
        kind: NativeCrashKind.watchdogKill,
        machException: null,
        signal: null,
        code: null,
        terminationCode: '0x8badf00d',
      ): (
        CrashSeverity.fatal,
        false,
        'WatchdogTermination',
        'Watchdog termination (0x8badf00d)',
      ),
      _record(
        kind: NativeCrashKind.anr,
        machException: null,
        signal: null,
        code: null,
      ): (
        CrashSeverity.fatal,
        false,
        'ApplicationNotResponding',
        'Application not responding',
      ),
      _record(
        kind: NativeCrashKind.memoryKill,
        machException: null,
        signal: null,
        code: null,
        images: const [],
        frames: const [],
      ): (
        CrashSeverity.fatal,
        false,
        'LowMemoryKill',
        'Killed for memory in the foreground',
      ),
      _record(
        kind: NativeCrashKind.memoryKill,
        machException: null,
        signal: 'SIGKILL',
        code: null,
        images: const [],
        frames: const [],
      ): (
        CrashSeverity.fatal,
        false,
        'ProbableLowMemoryKill',
        'Probably killed for memory in the foreground (SIGKILL)',
      ),
      _record(
        kind: NativeCrashKind.hang,
        machException: null,
        signal: null,
        code: null,
        durationMs: 2500,
      ): (
        CrashSeverity.warning,
        true,
        'Hang',
        'Main thread hung for 2.5 s',
      ),
      _record(
        kind: NativeCrashKind.diskWriteException,
        machException: null,
        signal: null,
        code: null,
        bytesWritten: 4300000000,
      ): (
        CrashSeverity.warning,
        true,
        'DiskWriteException',
        'Wrote 4.3 GB to disk',
      ),
      _record(
        source: NativeReportSource.jvm,
        machException: null,
        signal: null,
        code: null,
        exceptionClass: 'java.lang.IllegalStateException',
        exceptionMessage: 'Fragment not attached; user person@example.com',
        images: const [],
        frames: const [NativeFrame.symbol('com.example.Foo.bar', line: 42)],
      ): (
        CrashSeverity.fatal,
        false,
        'java.lang.IllegalStateException',
        'Fragment not attached; user [REDACTED]',
      ),
    };

    for (final entry in cases.entries) {
      test('${entry.value.$3} → ${entry.value.$1.name}', () {
        final event = _build(
          entry.key,
          _ledger(),
          privacyProfile: CrashPrivacyProfile.privacyDefault,
        )!;
        expect(event.severity, entry.value.$1);
        expect(event.handled, entry.value.$2);
        expect(event.exception.type, entry.value.$3);
        expect(event.exception.sanitizedMessage, entry.value.$4);
        expect(event.exception.stackTrace, nativeStackTraceMarker);
        expect(event.nativeCrash!.kind, entry.key.kind);
        expect(event.toJson()['schemaVersion'], CrashEvent.schemaVersion);
      });
    }

    test('messages never carry a run of ten digits', () {
      final event = _build(
        _record(code: '0x1234567890'),
        _ledger(),
        privacyProfile: CrashPrivacyProfile.privacyDefault,
      )!;
      expect(event.exception.sanitizedMessage, 'EXC_BAD_ACCESS (SIGBUS)');
      expect(event.nativeCrash!.code, '0x1234567890');
    });
  });

  group('privacy profiles', () {
    test('regulatedStrict carries the type as message and no trail', () {
      final event = _build(
        _record(
          exceptionClass: 'java.lang.IllegalStateException',
          exceptionMessage: 'detail',
        ),
        _ledger(),
        privacyProfile: CrashPrivacyProfile.regulatedStrict,
      )!;
      expect(event.exception.sanitizedMessage, event.exception.type);
      expect(event.breadcrumbs, isEmpty);
      expect(event.user, isNull);
      expect(event.extra, isEmpty);
    });

    for (final profile in [
      CrashPrivacyProfile.privacyDefault,
      CrashPrivacyProfile.custom,
    ]) {
      test(
        '${profile.name} carries the crashed run\'s trail, never identity',
        () {
          final event = _build(_record(), _ledger(), privacyProfile: profile)!;
          expect(event.breadcrumbs.map((crumb) => crumb.action), [
            'route.push',
            'list.open',
          ]);
          expect(event.user, isNull);
          expect(event.extra, isEmpty);
        },
      );
    }
  });

  test('a trail recorded with ids reaches the event without them', () {
    const id = '7d3f1c2a-9b4e-4f6a-8c1d-2e3f4a5b6c7d';
    final event = _build(
      _record(),
      _ledger(
        uiTrail: [
          TypedBreadcrumb(
            at: _t0,
            message: 'Opened /lists/$id',
            action: 'route.push',
            details: const {'route': '/lists/:id', 'list': id},
          ),
        ],
      ),
      privacyProfile: CrashPrivacyProfile.privacyDefault,
    )!;

    expect(event.breadcrumbs.single.message, 'Opened /lists/[REDACTED]');
    expect(event.breadcrumbs.single.details, {'route': '/lists/:id'});
    expect(event.breadcrumbDrops, const BreadcrumbDrops(detailsDropped: 1));
  });

  test('what the run left out of its trail counts with what goes now', () {
    final event = _build(
      _record(),
      _ledger(
        uiTrail: [
          _crumb('route.push'),
          TypedBreadcrumb(
            at: _t0,
            message: 'Opened',
            details: const {'password': 'x'},
          ),
        ],
        uiDrops: const BreadcrumbDrops(detailsDropped: 2, stepsDropped: 3),
      ),
      privacyProfile: CrashPrivacyProfile.privacyDefault,
    )!;

    expect(
      event.breadcrumbDrops,
      const BreadcrumbDrops(detailsDropped: 3, stepsDropped: 3),
    );
  });

  group('the app\'s diagnostics of the crashed run', () {
    const stored = <String, Map<String, Object?>>{
      'sync': {
        'pending': 3,
        'online': false,
        'last_at': '2026-09-25T08:00:00.000Z',
        'job': '7d3f1c2a-9b4e-4f6a-8c1d-2e3f4a5b6c7d',
        'state': 'retrying',
      },
    };
    Map<String, Object?>? sentWith(
      Map<String, Map<String, Object?>> groups, {
      bool withDiagnostics = true,
      CrashPrivacyProfile profile = CrashPrivacyProfile.privacyDefault,
    }) =>
        _build(
              _record(),
              _ledger(uiDiagnostics: groups),
              privacyProfile: profile,
              withDiagnostics: withDiagnostics,
            )!.toJson()['diagnostics']
            as Map<String, Object?>?;

    test('reach the event with the setting, and only then', () {
      expect(sentWith(stored), stored);
      expect(sentWith(stored, withDiagnostics: false), isNull);
      expect(sentWith(const {}), isNull);
    });

    test('are never sent under regulatedStrict', () {
      expect(
        sentWith(stored, profile: CrashPrivacyProfile.regulatedStrict),
        isNull,
      );
    });

    test('lose what the protocol refuses, counted with what the run left '
        'out', () {
      expect(
        sentWith({
          'sync': {'pending': 3, 'note': 'free text', 'list': <Object?>[]},
          'Not a key': {'a': 1},
          'noticebird': {'dropped_values': 2},
        }),
        {
          'sync': {'pending': 3},
          'noticebird': {'dropped_values': 5},
        },
      );
      expect(
        sentWith({
          'sync': {'pending': 3},
          'noticebird': {'dropped_values': 'many'},
        }),
        {
          'sync': {'pending': 3},
        },
      );
    });

    test('over 4 KiB lose the last groups, never the report', () {
      final sent = sentWith({
        for (var group = 0; group < 4; group++)
          'g$group': {for (var i = 0; i < 32; i++) 'k$i': 'v' * 40},
      })!;
      expect(sent.keys, ['g0', 'g1', 'noticebird']);
      expect(sent['noticebird'], {'dropped_values': 64});
    });

    test('of a run that only lends its metadata stay out', () {
      final event = _build(
        _record(),
        [
          ..._ledger(crashedRunHasEngines: false),
          NativeRecordedRun(
            runId: 'run-older',
            startedAt: _t0.subtract(const Duration(days: 1)),
            appVersion: '1.3.0',
            appBuild: '130',
            engines: const [
              NativeEngineRecord(
                sessionId: 'older_session_0000001',
                app: _crashedApp,
                platform: _crashedPlatform,
                diagnostics: stored,
              ),
            ],
          ),
        ],
        privacyProfile: CrashPrivacyProfile.privacyDefault,
        withDiagnostics: true,
      )!;
      expect(event.app, same(_crashedApp));
      expect(event.diagnostics, isNull);
    });

    test('fit beside the largest report there is', () {
      // Every other part at its limit, in the characters that take the most
      // bytes: an event too large would not be delivered at all.
      final event = _build(
        _record(
          terminationCode: '0x${'f' * 16}',
          exceptionClass: 'E' * CrashException.maxTypeLength,
          exceptionMessage: '€' * CrashException.maxMessageLength,
          images: [
            for (var i = 0; i < NativeCrashInfo.maxImages; i++)
              NativeImage(
                name: 'n' * NativeImage.maxNameLength,
                inApp: false,
                debugId: 'abcdefab' * 5,
                arch: NativeArch.arm64e,
              ),
          ],
          frames: [
            for (var i = 0; i < NativeCrashInfo.maxFrames; i++)
              NativeFrame.inImage(
                i % NativeCrashInfo.maxImages,
                NativeFrame.maxOffset,
                symbol: 's' * NativeFrame.maxSymbolLength,
              ),
          ],
        ),
        _ledger(
          uiRoute: '/${'€' * (CrashEvent.maxRouteTemplateLength - 1)}',
          uiTrail: [
            for (var i = 0; i < CrashEvent.maxBreadcrumbs; i++)
              _crumb('a' * 100, message: 'm' * 200),
          ],
          uiDiagnostics: {
            for (var group = 0; group < 4; group++)
              'g$group': {for (var i = 0; i < 32; i++) 'k$i': 'v' * 40},
          },
        ),
        privacyProfile: CrashPrivacyProfile.privacyDefault,
        withDiagnostics: true,
      )!;
      expect(event.nativeCrash!.frames, hasLength(NativeCrashInfo.maxFrames));
      expect(event.diagnostics, contains('g1'));
      expect(
        utf8.encode(event.toCanonicalJson()).length,
        // The app and the platform are short here: room for both at their
        // limits.
        lessThan(CrashEvent.maxEncodedBytes - 4096),
      );
    });
  });

  test('a breadcrumb the protocol refuses is left out alone, not the '
      'event', () {
    final event = _build(
      _record(),
      _ledger(
        uiTrail: [
          _crumb('route.push', message: '\u0000'),
          _crumb('list.open'),
        ],
      ),
      privacyProfile: CrashPrivacyProfile.privacyDefault,
    )!;

    expect(event.breadcrumbs.map((crumb) => crumb.action), ['list.open']);
    expect(event.breadcrumbDrops, const BreadcrumbDrops(stepsDropped: 1));
  });

  group('how the run ended', () {
    Map<String, Object?> nativeOf(
      NativeCrashRecord record, [
      List<NativeRecordedRun>? runs,
    ]) =>
        _build(
              record,
              runs ?? _ledger(),
              privacyProfile: CrashPrivacyProfile.privacyDefault,
            )!.toJson()['native']!
            as Map<String, Object?>;

    test('lastAliveAt is the last write of any engine of the crashed run', () {
      final native = nativeOf(
        _record(),
        _ledger(
          headlessUpdatedAt: _t0.add(const Duration(minutes: 50)),
          uiUpdatedAt: _t0.add(const Duration(minutes: 40)),
        ),
      );
      expect(native['lastAliveAt'], '2026-09-25T08:50:00.000Z');
    });

    test('a run in which no engine was recorded last lived when it '
        'started', () {
      final native = nativeOf(_record(), [
        _earlierRun(
          'run-older',
          startedAt: _t0.subtract(const Duration(days: 1)),
          updatedAt: _t0.subtract(const Duration(hours: 20)),
        ),
        ..._ledger(crashedRunHasEngines: false),
      ]);
      expect(native['lastAliveAt'], '2026-09-25T08:00:00.000Z');
    });

    test('lastAliveAt is the hang watch\'s sign of life when that is '
        'later', () {
      NativeRecordedRun aliveAt(DateTime? at) => NativeRecordedRun(
        runId: 'run-crashed',
        startedAt: _t0,
        aliveAt: at,
        engines: [
          NativeEngineRecord(
            sessionId: 'ui_session_0000000001',
            app: _crashedApp,
            platform: _crashedPlatform,
            updatedAt: _t0.add(const Duration(minutes: 40)),
          ),
        ],
      );
      final later = _t0.add(const Duration(minutes: 45));
      expect(aliveAt(later).lastAliveAt, later);
      expect(
        aliveAt(_t0.add(const Duration(minutes: 1))).lastAliveAt,
        _t0.add(const Duration(minutes: 40)),
      );
      expect(
        nativeOf(_record(runId: 'run-crashed'), [
          aliveAt(later),
        ])['lastAliveAt'],
        '2026-09-25T08:45:00.000Z',
      );
    });

    test('the hang a run ended in reaches the event of a fatal report', () {
      final hang = NativeMainThreadHang(
        startedAt: _t0.add(const Duration(minutes: 29)),
        durationMs: 7000,
      );
      expect(nativeOf(_record(mainThreadHang: hang))['mainThreadHang'], {
        'startedAt': '2026-09-25T08:29:00.000Z',
        'durationMs': 7000,
      });
      for (final (kind, hang) in [
        (NativeCrashKind.hang, hang),
        (
          NativeCrashKind.crash,
          NativeMainThreadHang(startedAt: _t0, durationMs: 600001),
        ),
      ]) {
        final native = nativeOf(
          _record(
            kind: kind,
            machException: null,
            signal: null,
            code: null,
            mainThreadHang: hang,
          ),
        );
        expect(native, isNot(contains('mainThreadHang')));
        expect(native['kind'], kind.name);
      }
    });

    test('a last sign of life no timestamp can name is left out alone', () {
      final native = nativeOf(
        _record(),
        _ledger(uiUpdatedAt: DateTime.utc(12026)),
      );
      expect(native, isNot(contains('lastAliveAt')));
      expect(native['kind'], 'crash');
    });

    test('only the time of a MetricKit report is an estimate', () {
      for (final source in [
        NativeReportSource.metricKit,
        NativeReportSource.exitInfo,
        NativeReportSource.jvm,
      ]) {
        expect(
          nativeOf(_record(source: source))['occurredAtEstimated'],
          source == NativeReportSource.metricKit ? isTrue : isNull,
          reason: source.name,
        );
      }
    });

    test('the termination a record holds reaches the event', () {
      expect(
        nativeOf(
          _record(
            terminationCode: '0x8badf00d',
            termination: const NativeTermination(
              state: NativeTerminationState.recognized,
              namespace: 'FRONTBOARD',
            ),
          ),
        )['termination'],
        {'state': 'recognized', 'namespace': 'FRONTBOARD'},
      );
      for (final state in [
        NativeTerminationState.unrecognized,
        NativeTerminationState.missing,
      ]) {
        expect(
          nativeOf(
            _record(termination: NativeTermination(state: state)),
          )['termination'],
          {'state': state.name},
        );
      }
    });

    test('a record without a termination says nothing of the reason', () {
      expect(nativeOf(_record()), isNot(contains('termination')));
      final withCode = nativeOf(_record(terminationCode: '0xb'));
      expect(withCode['terminationCode'], '0xb');
      expect(withCode, isNot(contains('termination')));
    });

    test('a termination the protocol refuses is left out alone', () {
      const recognized = NativeTermination(
        state: NativeTerminationState.recognized,
      );
      const missing = NativeTermination(state: NativeTerminationState.missing);
      for (final record in [
        _record(termination: recognized),
        _record(terminationCode: '0xb', termination: missing),
        _record(kind: NativeCrashKind.hang, termination: missing),
        _record(source: NativeReportSource.exitInfo, termination: missing),
      ]) {
        final native = nativeOf(record);
        expect(native, isNot(contains('termination')));
        expect(native['terminationCode'], record.terminationCode);
      }
    });

    test('a namespace that is none, or reads as personal data, is left out '
        'alone', () {
      for (final namespace in [
        'SIM_31612345678',
        'ACCESS_BEARER',
        'signal',
        'N' * 33,
      ]) {
        final event = _build(
          _record(
            termination: NativeTermination(
              state: NativeTerminationState.unrecognized,
              namespace: namespace,
            ),
          ),
          _ledger(),
          privacyProfile: CrashPrivacyProfile.privacyDefault,
        )!;
        expect(event.nativeCrash!.termination!.toJson(), {
          'state': 'unrecognized',
        }, reason: namespace);
        expect(_privacyMatches(event), isEmpty, reason: namespace);
      }
    });

    test('a namespace named after a credential stays', () {
      final event = _build(
        _record(
          termination: const NativeTermination(
            state: NativeTerminationState.unrecognized,
            namespace: 'ACCESS_TOKEN',
          ),
        ),
        _ledger(),
        privacyProfile: CrashPrivacyProfile.privacyDefault,
      )!;
      expect(event.nativeCrash!.termination!.namespace, 'ACCESS_TOKEN');
      expect(_privacyMatches(event), isEmpty);
    });
  });

  group('attribution', () {
    test('the delivering engine of the crashed run speaks for it', () {
      final event = _build(
        _record(),
        _ledger(),
        privacyProfile: CrashPrivacyProfile.privacyDefault,
      )!;
      expect(event.sessionId, 'ui_session_0000000001');
      expect(event.app, same(_crashedApp));
      expect(event.platform, same(_crashedPlatform));
      expect(event.routeTemplate, '/lists/:listId');
      expect(event.tags, {AllowedTag.foreground: true});
    });

    test('of several delivering engines the one that wrote last speaks for '
        'the run', () {
      NativeEngineRecord engine(
        String name, {
        DateTime? updatedAt,
        bool delivers = true,
      }) => NativeEngineRecord(
        sessionId: 'session_of_engine_$name',
        app: _crashedApp,
        platform: _crashedPlatform,
        delivers: delivers,
        updatedAt: updatedAt,
      );
      final engines = [
        engine('without_time'),
        engine('closed', updatedAt: _t0.add(const Duration(minutes: 5))),
        engine('started_after', updatedAt: _t0.add(const Duration(minutes: 9))),
        engine(
          'headless',
          updatedAt: _t0.add(const Duration(minutes: 20)),
          delivers: false,
        ),
      ];
      for (final order in [engines, engines.reversed.toList()]) {
        final event = _build(_record(), [
          NativeRecordedRun(
            runId: 'run-crashed',
            startedAt: _t0,
            appVersion: '1.3.0',
            appBuild: '130',
            engines: order,
          ),
        ], privacyProfile: CrashPrivacyProfile.privacyDefault)!;
        expect(event.sessionId, 'session_of_engine_started_after');
      }
    });

    test('a watched hang goes to the engine that delivered when it began, any '
        'other report to the one that wrote last', () {
      NativeEngineRecord engine(
        String name, {
        required int writtenAt,
        int? startedAt,
        bool delivers = true,
      }) => NativeEngineRecord(
        sessionId: 'session_of_engine_$name',
        app: _crashedApp,
        platform: _crashedPlatform,
        delivers: delivers,
        startedAt: startedAt == null
            ? null
            : _t0.add(Duration(minutes: startedAt)),
        updatedAt: _t0.add(Duration(minutes: writtenAt)),
      );
      final headless = engine(
        'headless',
        startedAt: 0,
        writtenAt: 60,
        delivers: false,
      );
      final closed = engine('closed', startedAt: 1, writtenAt: 10);
      final next = engine('next', startedAt: 20, writtenAt: 50);
      String speaker(
        int minute, {
        NativeReportSource source = NativeReportSource.hangWatch,
        NativeCrashKind kind = NativeCrashKind.hang,
        List<NativeEngineRecord>? engines,
      }) => _build(
        _record(
          source: source,
          kind: kind,
          occurredAt: _t0.add(Duration(minutes: minute)),
          machException: null,
          signal: null,
          code: null,
        ),
        [
          NativeRecordedRun(
            runId: 'run-crashed',
            startedAt: _t0,
            appVersion: '1.3.0',
            appBuild: '130',
            engines: engines ?? [next, headless, closed],
          ),
        ],
        privacyProfile: CrashPrivacyProfile.privacyDefault,
      )!.sessionId.replaceFirst('session_of_engine_', '');

      expect(speaker(5), 'closed');
      expect(speaker(30), 'next');
      expect(speaker(0), 'next', reason: 'none of them had started');
      expect(
        speaker(
          5,
          engines: [closed, engine('of_an_earlier_version', writtenAt: 50)],
        ),
        'of_an_earlier_version',
        reason: 'when it started is not known',
      );
      // MetricKit's time is the start of the period, which says nothing.
      expect(speaker(5, source: NativeReportSource.metricKit), 'next');
      // A crash ends its run, so it is of the engine that was there last,
      // whatever the clock did in between.
      expect(
        speaker(5, source: NativeReportSource.jvm, kind: NativeCrashKind.crash),
        'next',
      );
    });

    test('a record whose run the ledger no longer holds is not guessed onto '
        'another run', () {
      final event = _build(
        _record(runId: 'run-pruned', pid: 411),
        _ledger(uiUpdatedAt: _t0.add(const Duration(minutes: 40))),
        privacyProfile: CrashPrivacyProfile.privacyDefault,
      )!;
      expect(event.sessionId, startsWith('native_'));
      expect(event.app, same(_crashedApp), reason: 'lent by the same build');
      expect(event.routeTemplate, isNull);
      expect(event.breadcrumbs, isEmpty);
      expect(event.tags, isEmpty);
      expect(event.nativeCrash!.lastAliveAt, isNull);
      expect(event.occurredAt, _t0.add(const Duration(minutes: 30)));

      expect(
        _build(
          _record(
            source: NativeReportSource.exitInfo,
            runId: 'run-pruned',
            pid: 411,
            appVersion: null,
            appBuild: null,
          ),
          _ledger(),
          privacyProfile: CrashPrivacyProfile.privacyDefault,
        ),
        isNull,
        reason: 'and without a version its build is not known either',
      );
    });

    test('a headless-only run is attributed to its headless session', () {
      final ledger = _ledger();
      final crashed = ledger.first;
      final headlessOnly = [
        NativeRecordedRun(
          runId: crashed.runId,
          startedAt: crashed.startedAt,
          appVersion: crashed.appVersion,
          appBuild: crashed.appBuild,
          engines: [crashed.engines.first],
        ),
        ledger.last,
      ];
      final event = _build(
        _record(),
        headlessOnly,
        privacyProfile: CrashPrivacyProfile.privacyDefault,
      )!;
      expect(event.sessionId, 'headless_session_000001');
      expect(event.tags, {AllowedTag.foreground: false});
      expect(event.breadcrumbs.single.action, 'work.start');
    });

    test('the OS-reported foreground state wins over the ledger', () {
      final event = _build(
        _record(foreground: false),
        _ledger(),
        privacyProfile: CrashPrivacyProfile.privacyDefault,
      )!;
      expect(event.tags, {AllowedTag.foreground: false});
    });

    test('an exact run id wins over the time window', () {
      final event = _build(
        _record(
          runId: 'run-crashed',
          occurredAt: _t0.add(const Duration(hours: 5)),
        ),
        _ledger(),
        privacyProfile: CrashPrivacyProfile.privacyDefault,
      )!;
      expect(event.sessionId, 'ui_session_0000000001');
      // Clamped into the crashed run's window: before the next run started.
      expect(event.occurredAt, _t0.add(const Duration(hours: 2)));
    });

    test('a process id finds its run', () {
      final event = _build(
        _record(pid: 411, appVersion: null, appBuild: null),
        _ledger(),
        privacyProfile: CrashPrivacyProfile.privacyDefault,
      )!;
      expect(event.sessionId, 'ui_session_0000000001');
    });

    test('a MetricKit process id decides, also when its period began before '
        'the run', () {
      final event = _build(
        _record(pid: 411, occurredAt: _t0.subtract(const Duration(hours: 2))),
        [
          _earlierRun(
            'older',
            startedAt: _t0.subtract(const Duration(hours: 5)),
            pid: 300,
          ),
          ..._ledger(),
        ],
        privacyProfile: CrashPrivacyProfile.privacyDefault,
      )!;
      expect(event.sessionId, 'ui_session_0000000001');
      expect(event.occurredAt, _t0, reason: 'not before the run started');
    });

    test('of two runs with the MetricKit process id the one that lived last '
        'wins', () {
      // The clock was set back before the later run, so its start reads as
      // the earlier one.
      final event = _build(
        _record(pid: 411, occurredAt: _t0.add(const Duration(hours: 4))),
        [
          _earlierRun(
            'lived_last',
            startedAt: _t0,
            pid: 411,
            updatedAt: _t0.add(const Duration(hours: 3)),
          ),
          _earlierRun(
            'started_last',
            startedAt: _t0.add(const Duration(hours: 1)),
            pid: 411,
            updatedAt: _t0.add(const Duration(hours: 2)),
          ),
        ],
        privacyProfile: CrashPrivacyProfile.privacyDefault,
      )!;
      expect(event.sessionId, 'session_of_lived_last');
    });

    test('an Android process id does not find a run that started after the '
        'crash', () {
      final event =
          _build(_record(source: NativeReportSource.exitInfo, pid: 411), [
            _earlierRun('crashed', startedAt: _t0, pid: 411),
            _earlierRun(
              'pid_reused',
              startedAt: _t0.add(const Duration(hours: 1)),
              pid: 411,
            ),
          ], privacyProfile: CrashPrivacyProfile.privacyDefault)!;
      expect(event.sessionId, 'session_of_crashed');
    });

    test('a run with another process id is not the crashed one, whatever its '
        'time and build', () {
      for (final source in [
        NativeReportSource.metricKit,
        NativeReportSource.exitInfo,
      ]) {
        final event = _build(
          _record(source: source, pid: 999),
          _ledger(uiUpdatedAt: _t0.add(const Duration(minutes: 40))),
          privacyProfile: CrashPrivacyProfile.privacyDefault,
        )!;
        expect(event.sessionId, startsWith('native_'), reason: source.name);
        expect(event.app, same(_crashedApp));
        expect(event.routeTemplate, isNull);
        expect(event.breadcrumbs, isEmpty);
        expect(event.nativeCrash!.lastAliveAt, isNull);
      }
    });

    test('the time window finds the run without id or pid', () {
      final event = _build(
        _record(appVersion: null, appBuild: null),
        _ledger(),
        privacyProfile: CrashPrivacyProfile.privacyDefault,
      )!;
      expect(event.sessionId, 'ui_session_0000000001');
      expect(event.occurredAt, _t0.add(const Duration(minutes: 30)));
    });

    test('a crash before Dart started borrows metadata of the same build', () {
      final ledger = [
        ..._ledger(crashedRunHasEngines: false),
        NativeRecordedRun(
          runId: 'run-older',
          startedAt: _t0.subtract(const Duration(days: 1)),
          appVersion: '1.3.0',
          appBuild: '130',
          engines: [
            NativeEngineRecord(
              sessionId: 'older_session_0000001',
              app: _crashedApp,
              platform: _crashedPlatform,
              delivers: true,
              routeTemplate: '/older',
              foreground: true,
              breadcrumbs: [_crumb('older.trail')],
            ),
          ],
        ),
      ];
      final event = _build(
        _record(),
        ledger,
        privacyProfile: CrashPrivacyProfile.privacyDefault,
      )!;
      expect(event.app, same(_crashedApp));
      expect(event.sessionId, startsWith('native_'));
      expect(event.sessionId, isNot('older_session_0000001'));
      expect(event.routeTemplate, isNull);
      expect(event.breadcrumbs, isEmpty);
      expect(event.tags, isEmpty, reason: 'the foreground was another run\'s');
    });

    test('a report that matches no known build is dropped', () {
      expect(
        _build(
          _record(
            appVersion: '0.9.0',
            appBuild: '90',
            occurredAt: _t0.subtract(const Duration(days: 3)),
          ),
          _ledger(),
          privacyProfile: CrashPrivacyProfile.privacyDefault,
        ),
        isNull,
      );
      expect(
        _build(
          _record(),
          _ledger(crashedRunHasEngines: false),
          privacyProfile: CrashPrivacyProfile.privacyDefault,
        ),
        isNull,
        reason: 'no engine of build 130 anywhere to lend metadata',
      );
    });

    test('a report of a run the collector excludes is dropped', () {
      final ledger = _ledger();
      final crashed = ledger.first;
      final excluded = [
        NativeRecordedRun(
          runId: crashed.runId,
          startedAt: crashed.startedAt,
          appVersion: crashed.appVersion,
          appBuild: crashed.appBuild,
          reportable: false,
          engines: crashed.engines,
        ),
        NativeRecordedRun(
          runId: 'run-release',
          startedAt: _t0.subtract(const Duration(days: 1)),
          appVersion: crashed.appVersion,
          appBuild: crashed.appBuild,
          engines: crashed.engines,
        ),
        ledger.last,
      ];
      expect(
        _build(
          _record(),
          excluded,
          privacyProfile: CrashPrivacyProfile.privacyDefault,
        ),
        isNull,
        reason: 'the debug run is matched and dropped, not re-attributed',
      );
    });

    test('an abort message follows the composed message', () {
      final event = _build(
        _record(
          source: NativeReportSource.exitInfo,
          machException: null,
          signal: 'SIGABRT',
          code: null,
          exceptionMessage: 'Check failed: token=abc123 ok',
        ),
        _ledger(),
        privacyProfile: CrashPrivacyProfile.privacyDefault,
      )!;
      expect(
        event.exception.sanitizedMessage,
        'SIGABRT: Check failed: [REDACTED] ok',
      );
      expect(
        _build(
          _record(signal: 'SIGABRT', exceptionMessage: 'Check failed'),
          _ledger(),
          privacyProfile: CrashPrivacyProfile.regulatedStrict,
        )!.exception.sanitizedMessage,
        'EXC_BAD_ACCESS/SIGABRT',
      );
    });

    test('a report in the current run\'s window is not guessed onto it', () {
      final event = _build(
        _record(
          appVersion: null,
          appBuild: null,
          occurredAt: _t0.add(const Duration(hours: 3)),
        ),
        _ledger(),
        privacyProfile: CrashPrivacyProfile.privacyDefault,
      );
      expect(event, isNull);
    });
  });

  group('a hang of the run that delivers it', () {
    // The current run, with a route and a step of its own, after an earlier
    // one.
    final runs = [
      _ledger().first,
      NativeRecordedRun(
        runId: 'run-current',
        startedAt: _t0.add(const Duration(hours: 2)),
        pid: 512,
        appVersion: '1.3.0',
        appBuild: '130',
        isCurrent: true,
        engines: [
          NativeEngineRecord(
            sessionId: 'current_session_000001',
            app: _crashedApp,
            platform: _crashedPlatform,
            delivers: true,
            routeTemplate: '/now',
            breadcrumbs: [_crumb('list.sort', minute: 130)],
            updatedAt: _t0.add(const Duration(hours: 3)),
          ),
        ],
      ),
    ];
    CrashEvent? build(NativeCrashRecord record) => _build(
      record,
      runs,
      privacyProfile: CrashPrivacyProfile.privacyDefault,
    );

    test('is its own by its process id, with its route and trail', () {
      for (final kind in [
        NativeCrashKind.hang,
        NativeCrashKind.diskWriteException,
      ]) {
        final event = build(
          _record(
            kind: kind,
            pid: 512,
            machException: null,
            signal: null,
            code: null,
          ),
        )!;
        expect(event.sessionId, 'current_session_000001');
        expect(event.routeTemplate, '/now');
        expect(event.breadcrumbs.single.action, 'list.sort');
        expect(event.occurredAt, _t0.add(const Duration(hours: 2)));
        expect(event.nativeCrash!.lastAliveAt, isNull, reason: 'it lives on');
      }
    });

    test('is its own by the run id the hang watch names', () {
      final event = build(
        _record(
          kind: NativeCrashKind.hang,
          source: NativeReportSource.hangWatch,
          runId: 'run-current',
          occurredAt: _t0.add(const Duration(minutes: 150)),
          durationMs: 3200,
          machException: null,
          signal: null,
          code: null,
          images: const [],
          frames: const [],
        ),
      )!;
      expect(event.sessionId, 'current_session_000001');
      expect(event.occurredAt, _t0.add(const Duration(minutes: 150)));
      expect(event.nativeCrash!.toJson(), {
        'kind': 'hang',
        'source': 'hangWatch',
        'durationMs': 3200,
      });
    });

    test('is not guessed onto it without either', () {
      final event = build(
        _record(
          kind: NativeCrashKind.hang,
          occurredAt: _t0.add(const Duration(hours: 3)),
          machException: null,
          signal: null,
          code: null,
        ),
      )!;
      expect(event.sessionId, 'ui_session_0000000001');
    });

    test('and a crash with its process id is of an earlier run', () {
      final event = build(_record(pid: 512));
      expect(event?.sessionId, isNot('current_session_000001'));
    });
  });

  group('what a redaction pattern would match', () {
    test('compiler hash suffixes and long digit runs leave symbols', () {
      final event = _build(
        _record(
          images: const [
            NativeImage(name: 'libart.so', inApp: false),
            NativeImage(name: 'libvendor1234567890.so', inApp: false),
          ],
          frames: const [
            NativeFrame.inImage(
              0,
              3950128,
              symbol:
                  'art::interpreter::Execute_art::Thread___bool___.__uniq.112435418011751916792819755956732575238.llvm.15926011731833139376_',
            ),
            NativeFrame.inImage(1, 16, symbol: 'call_31612345678'),
            NativeFrame.symbol('auth::token::Parse'),
          ],
        ),
        _ledger(),
        privacyProfile: CrashPrivacyProfile.privacyDefault,
      )!;
      final native = event.nativeCrash!;
      expect(
        native.frames[0].symbol,
        'art::interpreter::Execute_art::Thread___bool____',
      );
      expect(native.frames[1].symbol, 'call_316123456');
      expect(native.frames[2].symbol, 'auth..token..Parse');
      expect(native.images[1].name, 'libvendor123456789.so');
      expect(_privacyMatches(event), isEmpty);
    });

    group('a symbol that reads as personal data keeps its words', () {
      final cases = <String, (List<String>, List<String>)>{
        'an IPv4 address in a version': (
          ['Codec.1.2.3.4.decode'],
          ['Codec.1_2_3_4.decode'],
        ),
        'a JWT-shaped name': (
          ['eyJhbGciOi.eyJzdWIiOi.c2ln'],
          ['eyJhbGciOi_eyJzdWIiOi_c2ln'],
        ),
        'bearer at the end, before the next value': (
          ['AuthHeader.bearer'],
          ['AuthHeader.bearer_'],
        ),
        'a credential word before a symbol from the root namespace': (
          ['Session.refreshToken', '::alloc'],
          ['Session.refreshToken_', '::alloc'],
        ),
        'bearer at the end of the longest symbol': (
          ['${'x' * 194}bearer'],
          ['${'x' * 194}beare_'],
        ),
      };

      for (final MapEntry(key: name, value: (symbols, safe)) in cases.entries) {
        test(name, () {
          final event = _build(
            _record(
              images: const [],
              frames: [for (final s in symbols) NativeFrame.symbol(s)],
            ),
            _ledger(),
            privacyProfile: CrashPrivacyProfile.privacyDefault,
          )!;
          expect(event.nativeCrash!.frames.map((frame) => frame.symbol), safe);
          expect(_privacyMatches(event), isEmpty);
        });
      }
    });

    test('image names lose IPv4 addresses, UUIDs and phone numbers', () {
      final event = _build(
        _record(
          images: const [
            NativeImage(name: 'libhost-10.0.0.12.so', inApp: false),
            NativeImage(
              name: 'Plugin-7d3f1c2a-9b4e-4f6a-8c1d-2e3f4a5b6c7d',
              inApp: true,
            ),
            NativeImage(name: 'libcall-555-123-4567.so', inApp: false),
          ],
          frames: const [
            NativeFrame.inImage(0, 16),
            NativeFrame.inImage(1, 32),
            NativeFrame.inImage(2, 48),
          ],
        ),
        _ledger(),
        privacyProfile: CrashPrivacyProfile.privacyDefault,
      )!;
      expect(event.nativeCrash!.images.map((image) => image.name), [
        'libhost-redacted.so',
        'Plugin-redacted',
        'libcall-redacted.so',
      ]);
      expect(_privacyMatches(event), isEmpty);
    });

    test('a route an earlier version recorded with an address is redacted', () {
      final event = _build(
        _record(),
        _ledger(uiRoute: '/invite/person@example.com'),
        privacyProfile: CrashPrivacyProfile.privacyDefault,
      )!;
      expect(event.routeTemplate, '/invite/[REDACTED]');
      expect(_privacyMatches(event), isEmpty);
    });

    test('messages lose phone-like digit runs and IPv4 addresses', () {
      final event = _build(
        _record(
          exceptionClass: 'java.lang.IllegalArgumentException',
          exceptionMessage: 'Index 1234567890 out of range for 10.0.0.12',
        ),
        _ledger(),
        privacyProfile: CrashPrivacyProfile.privacyDefault,
      )!;
      expect(
        event.exception.sanitizedMessage,
        'Index [REDACTED] out of range for [REDACTED]',
      );
      expect(_privacyMatches(event), isEmpty);
    });
  });

  group('event id', () {
    test('is deterministic, UUID-shaped version 8, and per report', () {
      final first = nativeCrashEventId('a' * 64);
      expect(nativeCrashEventId('a' * 64), first);
      expect(nativeCrashEventId('b' * 64), isNot(first));
      expect(
        first,
        matches(
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-8[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ),
        ),
      );
    });
  });

  group('delivery', () {
    test(
      'an engine that never asks delivers nothing but records its run',
      () async {
        final collector = _FakeCollector(
          batches: [
            NativeCrashBatch(records: [_record()], runs: _ledger()),
          ],
        );
        client(collector).addBreadcrumb('Opened page', action: 'home.open');
        await Future<void>.delayed(Duration.zero);

        expect(collector.starts.single.sessionId, 'current_session_000001');
        expect(collector.starts.single.app, same(_app));
        expect(collector.claims, 0);
        expect(transport.events, isEmpty);
      },
    );

    test(
      'reports are delivered, settled per outcome, and the live trail kept',
      () async {
        final collector = _FakeCollector(
          batches: [
            NativeCrashBatch(
              records: [
                _record(),
                _record(
                  recordId: 'b' * 64,
                  appVersion: '0.1.0',
                  appBuild: '1',
                  occurredAt: _t0.subtract(const Duration(days: 9)),
                ),
                _record(
                  recordId: 'c' * 64,
                  kind: NativeCrashKind.hang,
                  machException: null,
                  signal: null,
                  code: null,
                  durationMs: 900,
                ),
              ],
              runs: _ledger(),
            ),
          ],
        );
        final reporter = client(
          collector,
          shouldCapture: (error) =>
              error is! NativeCrashRecord || error.kind != NativeCrashKind.hang,
        )..addBreadcrumb('Opened page', action: 'home.open');

        final results = await reporter.reportNativeCrashes();

        expect(results.map((result) => result.outcome), [
          CaptureOutcome.sent,
          CaptureOutcome.dropped,
          CaptureOutcome.ignored,
        ]);
        expect(collector.settled, [
          (_record().recordId, true),
          ('b' * 64, true),
          ('c' * 64, true),
        ]);
        expect(
          transport.events.single['eventId'],
          nativeCrashEventId(_record().recordId),
        );
        expect(reporter.recentBreadcrumbs.single.action, 'home.open');
        expect(collector.lastMax, NoticebirdClient.maxNativeCrashesPerBatch);
      },
    );

    test('a failed send queues the event and keeps the claim', () async {
      transport.failure = StateError('offline');
      final collector = _FakeCollector(
        batches: [
          NativeCrashBatch(records: [_record()], runs: _ledger()),
        ],
      );
      final reporter = client(collector);

      expect(
        (await reporter.reportNativeCrashes()).map((result) => result.outcome),
        [CaptureOutcome.queued],
      );
      expect(collector.settled.single.$2, isFalse);
      expect(reporter.pendingCount, 1);

      transport.failure = null;
      await reporter.flush();
      expect(
        transport.events.single['eventId'],
        nativeCrashEventId(_record().recordId),
      );
    });

    test('a resend of the same report is the same event', () async {
      for (var launch = 0; launch < 2; launch++) {
        final collector = _FakeCollector(
          batches: [
            NativeCrashBatch(records: [_record()], runs: _ledger()),
          ],
        );
        await client(collector).reportNativeCrashes();
      }
      expect(transport.events, hasLength(2));
      expect(
        transport.events.first['eventId'],
        transport.events.last['eventId'],
      );
      expect(transport.canonical.first, transport.canonical.last);
    });

    test('native reports bypass the deduplication window', () async {
      final collector = _FakeCollector(
        batches: [
          NativeCrashBatch(
            records: [
              for (final id in ['1', '2', '3']) _record(recordId: id * 64),
            ],
            runs: _ledger(),
          ),
        ],
      );
      final results = await client(
        collector,
        deduplicationWindow: const Duration(hours: 1),
      ).reportNativeCrashes();
      expect(
        results.map((result) => result.outcome),
        List.filled(3, CaptureOutcome.sent),
      );
    });

    test('at most ten reports are delivered per batch', () async {
      final collector = _FakeCollector(
        batches: [
          NativeCrashBatch(
            records: [
              for (var index = 0; index < 12; index++)
                _record(recordId: index.toRadixString(16).padLeft(64, '0')),
            ],
            runs: _ledger(),
          ),
        ],
      );
      final results = await client(collector).reportNativeCrashes();
      expect(results, hasLength(10));
      expect(collector.settled, hasLength(10));
    });

    test('a report arriving later in the run is delivered too', () async {
      final collector = _FakeCollector(
        batches: [const NativeCrashBatch(records: [], runs: [])],
      );
      final reporter = client(collector);
      expect(await reporter.reportNativeCrashes(), isEmpty);

      collector.arrivals.add(
        NativeCrashBatch(records: [_record()], runs: _ledger()),
      );
      await _drain();

      expect(transport.events.single['native'], isNotNull);
      expect(collector.settled.single, (_record().recordId, true));
    });

    test('a second call delivers nothing more', () async {
      final collector = _FakeCollector(
        batches: [
          NativeCrashBatch(records: [_record()], runs: _ledger()),
        ],
      );
      final reporter = client(collector);
      await reporter.reportNativeCrashes();
      expect(await reporter.reportNativeCrashes(), isEmpty);
      expect(collector.claims, 1);
    });

    test('without a collector nothing happens', () async {
      expect(await client(null).reportNativeCrashes(), isEmpty);
    });

    test('a record the platform refuses for good is dropped, settled as '
        'delivered and not queued', () async {
      final bodies = <String>[];
      final api = CrashHttpTransport(
        apiUrl: CrashHttpTransport.hostedApiUrl,
        publishableKey: 'crash_pk_test_123456',
        httpClient: MockClient((request) async {
          bodies.add(request.body);
          return http.Response('{"error":"privacy_rejected"}', 422);
        }),
      );
      final collector = _FakeCollector(
        batches: [
          NativeCrashBatch(records: [_record()], runs: _ledger()),
        ],
      );
      final reporter = client(collector, via: api);

      expect(
        (await reporter.reportNativeCrashes()).map((result) => result.outcome),
        [CaptureOutcome.dropped],
      );
      expect(bodies, hasLength(1));
      expect(collector.settled.single, (_record().recordId, true));
      expect(reporter.pendingCount, 0);
    });

    test('a malformed record is dropped and settled, never thrown', () async {
      final collector = _FakeCollector(
        batches: [
          NativeCrashBatch(
            records: [
              _record(frames: const [NativeFrame.inImage(5, 12)]),
            ],
            runs: _ledger(),
          ),
        ],
      );
      expect(
        (await client(
          collector,
        ).reportNativeCrashes()).map((result) => result.outcome),
        [CaptureOutcome.dropped],
      );
      expect(collector.settled.single.$2, isTrue);
      expect(transport.events, isEmpty);
    });

    test('the facade delegates', () async {
      final collector = _FakeCollector(
        batches: [
          NativeCrashBatch(records: [_record()], runs: _ledger()),
        ],
      );
      Noticebird.attach(client(collector));
      addTearDown(Noticebird.detach);
      expect(
        (await Noticebird.reportNativeCrashes())!.map(
          (result) => result.outcome,
        ),
        [CaptureOutcome.sent],
      );
    });
  });

  group('run state', () {
    test(
      'breadcrumbs, route changes and a clear reach the collector',
      () async {
        final collector = _FakeCollector();
        final reporter = client(collector);
        await Future<void>.delayed(Duration.zero);
        reporter
          ..addBreadcrumb('Opened page', action: 'home.open')
          ..setRouteTemplate('/lists/:listId')
          ..clearBreadcrumbs();

        final latest = collector.updates.last;
        expect(latest.routeTemplate, '/lists/:listId');
        expect(latest.breadcrumbs, isEmpty);
        expect(
          collector.updates.any((state) => state.breadcrumbs.isNotEmpty),
          isTrue,
        );
      },
    );

    test('the collector keeps the trail without ids', () async {
      const id = '7d3f1c2a-9b4e-4f6a-8c1d-2e3f4a5b6c7d';
      final collector = _FakeCollector();
      final reporter = client(collector);
      await Future<void>.delayed(Duration.zero);
      reporter.addBreadcrumb(
        'Opened /lists/$id',
        action: 'route.push',
        details: const {'route': '/lists/:id', 'list': id},
      );

      final kept = collector.updates.last.breadcrumbs.single;
      expect(kept.message, 'Opened /lists/[REDACTED]');
      expect(kept.details, {'route': '/lists/:id'});
      expect(reporter.recentBreadcrumbs.single.details['list'], id);
      expect(
        collector.updates.last.breadcrumbDrops,
        const BreadcrumbDrops(detailsDropped: 1),
        reason: 'what the run left out travels with its trail',
      );
    });

    test('a breadcrumb the protocol refuses is left out of the run state '
        'alone', () async {
      final collector = _FakeCollector();
      final reporter = client(collector);
      await Future<void>.delayed(Duration.zero);
      reporter
        ..addBreadcrumb('Opened page', action: 'route.push')
        ..addBreadcrumb('\u0000', action: 'list.load')
        ..addBreadcrumb('Closed page', action: 'route.pop');

      expect(collector.updates.last.breadcrumbs.map((crumb) => crumb.action), [
        'route.push',
        'route.pop',
      ]);
    });

    test('without nativeCrashDiagnostics, or under regulatedStrict, the app is '
        'not asked for its groups', () async {
      for (final (setting, profile) in [
        (false, CrashPrivacyProfile.privacyDefault),
        (true, CrashPrivacyProfile.regulatedStrict),
      ]) {
        var asked = 0;
        final collector = _FakeCollector();
        client(
          collector,
          profile: profile,
          nativeCrashDiagnostics: setting,
          contextDiagnostics: () {
            asked++;
            return {
              'sync': {'pending': 1},
            };
          },
        ).addBreadcrumb('Opened page');
        await Future<void>.delayed(Duration.zero);

        expect(asked, 0);
        expect(collector.updates, isNotEmpty);
        expect(
          collector.updates.every((state) => state.diagnostics.isEmpty),
          isTrue,
        );
      }
    });

    test('the run state holds the groups as they are now, sanitised as a '
        'feedback report\'s within 4 KiB', () {
      final collector = _FakeCollector();
      var groups = <String, Map<String, Object?>>{
        'sync': {
          'pending': 3,
          'state': CaptureOutcome.queued,
          'at': DateTime.utc(2026, 9, 25, 8),
          'note': 'a note in words',
        },
        'noticebird': {'mine': 1},
      };
      final reporter = client(
        collector,
        nativeCrashDiagnostics: true,
        contextDiagnostics: () => groups,
      )..addBreadcrumb('One');
      expect(collector.updates.last.diagnostics, {
        'sync': {
          'pending': 3,
          'state': 'queued',
          'at': '2026-09-25T08:00:00.000Z',
        },
        'noticebird': {'dropped_values': 2},
      });

      groups = {
        for (var group = 0; group < 4; group++)
          'g$group': {for (var i = 0; i < 32; i++) 'k$i': 'v' * 40},
      };
      reporter.addBreadcrumb('Two');
      final large = collector.updates.last.diagnostics;
      expect(large.keys, ['g0', 'g1', 'noticebird']);
      expect(
        utf8.encode(jsonEncode(large)).length,
        lessThanOrEqualTo(CrashEvent.maxDiagnosticsBytes),
      );
    });

    test('groups that throw cost only themselves', () {
      final collector = _FakeCollector();
      var fails = false;
      final reporter = client(
        collector,
        nativeCrashDiagnostics: true,
        contextDiagnostics: () => fails
            ? throw StateError('observer gone')
            : {
                'sync': {'pending': 1},
              },
      )..addBreadcrumb('One');
      expect(collector.updates.last.diagnostics, isNotEmpty);

      fails = true;
      reporter.addBreadcrumb('Two');
      expect(collector.updates.last.diagnostics, isEmpty);
      expect(collector.updates.last.breadcrumbs.last.message, 'Two');
    });

    test('groups that record a step themselves are asked once, and the step is '
        'in the same state', () {
      final collector = _FakeCollector();
      var asked = 0;
      late final NoticebirdClient reporter;
      reporter = client(
        collector,
        nativeCrashDiagnostics: true,
        contextDiagnostics: () {
          asked++;
          reporter.addBreadcrumb('Asked $asked');
          return {
            'sync': {'pending': asked},
          };
        },
      );
      reporter.addBreadcrumb('One');
      expect(asked, 1);
      expect(collector.updates.last.breadcrumbs.map((step) => step.message), [
        'One',
        'Asked 1',
      ]);
      expect(collector.updates.last.diagnostics, {
        'sync': {'pending': 1},
      });

      // A feedback moment asks too: the run state its step writes keeps the
      // groups the run last had.
      final moment = reporter.feedbackMoment();
      expect(asked, 2);
      expect(moment.contextDiagnostics, {
        'sync': {'pending': 2},
      });
      expect(collector.updates.last.breadcrumbs.last.message, 'Asked 2');
      expect(collector.updates.last.diagnostics, {
        'sync': {'pending': 1},
      });
    });

    test('regulatedStrict hands over no trail', () async {
      final collector = _FakeCollector();
      client(collector, profile: CrashPrivacyProfile.regulatedStrict)
        ..addBreadcrumb('Opened page', action: 'home.open')
        ..setRouteTemplate('/home');
      await Future<void>.delayed(Duration.zero);

      expect(
        collector.starts.single.privacyProfile,
        CrashPrivacyProfile.regulatedStrict,
      );
      expect(
        collector.updates.every((state) => state.breadcrumbs.isEmpty),
        isTrue,
      );
      expect(collector.updates.last.routeTemplate, '/home');
    });

    test('the trail is the run\'s: a step a sent event carried stays, until '
        'the host clears it', () async {
      final collector = _FakeCollector();
      final reporter = client(collector);
      for (var index = 0; index < 10; index++) {
        reporter.addBreadcrumb('Step $index');
      }
      await reporter.captureException(StateError('x'), StackTrace.empty);
      reporter.addBreadcrumb('Step 10');
      expect(collector.updates.last.breadcrumbs.map((step) => step.message), [
        for (var index = 0; index <= 10; index++) 'Step $index',
      ]);

      reporter.clearBreadcrumbs();
      expect(collector.updates.last.breadcrumbs, isEmpty);
    });
  });

  group('fault injection', () {
    test('a collector that throws everywhere never escapes', () async {
      final collector = _FakeCollector()
        ..onStart = (() async => throw StateError('start'))
        ..throwOnClaim = StateError('claim')
        ..throwOnUpdate = StateError('update')
        ..throwOnStop = StateError('stop');
      final reporter = client(collector)
        ..addBreadcrumb('Opened page', action: 'home.open');
      expect(await reporter.reportNativeCrashes(), isEmpty);
      reporter
        ..setRouteTemplate('/home')
        ..close();
      await _drain();
      expect(reporter.recentBreadcrumbs, hasLength(1));
    });

    test('a failing settle costs nothing but the claim', () async {
      final collector = _FakeCollector(
        batches: [
          NativeCrashBatch(records: [_record()], runs: _ledger()),
        ],
      )..throwOnSettle = StateError('settle');
      expect(
        (await client(
          collector,
        ).reportNativeCrashes()).map((result) => result.outcome),
        [CaptureOutcome.sent],
      );
    });

    test('a collector that never answers does not block the caller', () {
      fakeAsync((async) {
        final never = Completer<void>();
        final collector = _FakeCollector()..onStart = () => never.future;
        List<CaptureResult>? results;

        client(
          collector,
        ).reportNativeCrashes().then((value) => results = value);
        async.elapse(const Duration(seconds: 30));

        expect(results, isEmpty);
      });
    });

    test('a claim stream that never emits gives up on the first batch', () {
      fakeAsync((async) {
        final collector = _NeverClaims();
        List<CaptureResult>? results;
        client(
          collector,
        ).reportNativeCrashes().then((value) => results = value);
        async.elapse(const Duration(seconds: 30));
        expect(results, isEmpty);
      });
    });
  });
}

Future<void> _drain() async {
  for (var turn = 0; turn < 20; turn++) {
    await Future<void>.delayed(Duration.zero);
  }
}

final class _NeverClaims implements NativeCrashCollector {
  @override
  Future<void> start(NativeRunInfo run) async {}

  @override
  void update(NativeRunState Function() state) {}

  @override
  Stream<NativeCrashBatch> claimed({int max = 10}) =>
      StreamController<NativeCrashBatch>().stream;

  @override
  Future<void> settle(String recordId, {required bool delivered}) async {}

  @override
  Future<void> stop() async {}
}
