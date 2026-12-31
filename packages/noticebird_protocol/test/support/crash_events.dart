// Events built as a client builds them, for the crash event's tests: each
// argument defaults to the value of `test/fixtures/v8_event.json`.

import 'dart:convert';
import 'dart:io';

import 'package:noticebird_protocol/noticebird_protocol.dart';
import 'package:test/test.dart';

/// `test/fixtures/v8_event.json`, decoded.
Map<String, Object?> v8Fixture() => Map<String, Object?>.from(
  jsonDecode(File('test/fixtures/v8_event.json').readAsStringSync()) as Map,
);

const v8Exception = CrashException(
  type: 'SyncRefused',
  sanitizedMessage: 'Refused: 23505 on collections',
  stackTrace: '#0 SyncWriter.push (package:app_sync/sync_writer.dart:88:5)',
  appPackages: ['app_lists', 'app_sync'],
);

const v8Diagnostics = {
  'sync': {
    'pending': DiagnosticScalar(3),
    'online': DiagnosticScalar(false),
    'lastPullAt': DiagnosticTimestamp('2026-07-11T10:14:00.000Z'),
  },
};

const v8App = AppMetadata(
  name: 'justorganize',
  version: '1.0.0',
  build: '100',
  release: 'justorganize@1.0.0+100',
);

const v8Platform = PlatformMetadata(
  platform: CrashPlatform.macos,
  osVersion: '15.5',
  deviceClass: 'desktop',
);

TypedBreadcrumb v8Breadcrumb({
  String message = 'Opened page',
  String? action = 'route.push',
  String? category = 'navigation',
  BreadcrumbLevel? level = BreadcrumbLevel.info,
  Map<String, Object> details = const {
    'route': '/lists/:listId',
    'from': '/',
    'items.count': 3,
    'fromCache': false,
  },
}) => TypedBreadcrumb(
  at: DateTime.utc(2026, 7, 11, 10, 14, 59),
  message: message,
  action: action,
  category: category,
  level: level,
  details: details,
);

/// The fixture's second step: a time and a message, nothing else.
final v8MinimalBreadcrumb = TypedBreadcrumb(
  at: DateTime.utc(2026, 7, 11, 10, 14, 59, 500),
  message: 'Synced the list',
);

/// The fixture's event, with any field replaced.
CrashEvent v8Event({
  String eventId = '0197f232-2bd8-7000-8000-000000000005',
  CrashException exception = v8Exception,
  AppMetadata app = v8App,
  PlatformMetadata platform = v8Platform,
  String? routeTemplate = '/lists/:listId',
  String sessionId = 'random_session_123456',
  CrashUser? user = const CrashUser(id: 'user_abc123'),
  Map<AllowedTag, TagScalar> tags = const {
    AllowedTag.feature: 'lists',
    AllowedTag.foreground: true,
  },
  Map<String, Object?> extra = const {'retry_count': 2},
  List<TypedBreadcrumb>? breadcrumbs,
  NativeCrashInfo? nativeCrash,
  List<String>? groupingKey = const ['sync-refusal', '23505', 'collections'],
  BreadcrumbDrops? breadcrumbDrops = const BreadcrumbDrops(detailsDropped: 1),
  CrashDependency? dependency = const CrashDependency(
    name: 'database',
    failure: DependencyFailure.unavailable,
    code: '25P02',
  ),
  Map<String, Map<String, DiagnosticValue>>? diagnostics = v8Diagnostics,
}) => CrashEvent(
  eventId: eventId,
  occurredAt: DateTime.utc(2026, 7, 11, 10, 15),
  severity: CrashSeverity.error,
  handled: false,
  exception: exception,
  app: app,
  platform: platform,
  routeTemplate: routeTemplate,
  sessionId: sessionId,
  user: user,
  tags: tags,
  extra: extra,
  breadcrumbs: breadcrumbs ?? [v8Breadcrumb(), v8MinimalBreadcrumb],
  nativeCrash: nativeCrash,
  groupingKey: groupingKey,
  breadcrumbDrops: breadcrumbDrops,
  dependency: dependency,
  diagnostics: diagnostics,
);

/// A native crash as MetricKit reports one: a frame in no image, two in the
/// app's engine and one in a system library.
const metricKitCrash = NativeCrashInfo(
  kind: NativeCrashKind.crash,
  source: NativeReportSource.metricKit,
  machException: 'EXC_BAD_ACCESS',
  signal: 'SIGBUS',
  code: '0x32',
  images: [
    NativeImage(
      name: 'Flutter',
      inApp: true,
      debugId: '4c4c44e555553144a13dcc7994841aac',
      arch: NativeArch.arm64,
    ),
    NativeImage(
      name: 'libdispatch.dylib',
      inApp: false,
      debugId: '8e5c2f1a9b3d47e6a0c4d2b1f7e9a3c5',
      arch: NativeArch.arm64,
    ),
  ],
  frames: [
    NativeFrame.unknown(),
    NativeFrame.inImage(0, 10481952),
    NativeFrame.inImage(0, 5402168),
    NativeFrame.inImage(1, 17104),
  ],
);

/// A native event, as a client builds one of [native]: the marker as its
/// stack trace, and no grouping key or dependency.
CrashEvent nativeEvent([
  NativeCrashInfo native = metricKitCrash,
  Map<String, Map<String, DiagnosticValue>>? diagnostics,
]) => v8Event(
  exception: const CrashException(
    type: 'EXC_BAD_ACCESS/SIGBUS',
    sanitizedMessage: 'EXC_BAD_ACCESS (SIGBUS) code 0x32',
    stackTrace: nativeStackTraceMarker,
  ),
  nativeCrash: native,
  groupingKey: null,
  dependency: null,
  diagnostics: diagnostics,
);

/// Refused with [violation] at [path].
Matcher refusedWith(ProtocolViolation violation, String path) => throwsA(
  isA<ProtocolException>()
      .having((error) => error.violation, 'violation', violation)
      .having((error) => error.path, 'path', path),
);

/// [event] refused by both writers with [violation] at [path].
void expectRefused(CrashEvent event, ProtocolViolation violation, String path) {
  expect(event.toJson, refusedWith(violation, path), reason: path);
  expect(event.toCanonicalJson, refusedWith(violation, path), reason: path);
}
