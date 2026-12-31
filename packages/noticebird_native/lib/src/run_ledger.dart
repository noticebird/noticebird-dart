import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:noticebird/noticebird.dart';

import 'moment.dart';

/// This engine's entry in the run ledger (the native contract), and the reader
/// of the whole ledger.
///
/// The native side writes each run's `run.json` at plugin registration; every
/// engine writes its own `engine-<id>.json` beside it: at start, on a change of
/// route or trail (at most once per [writeInterval]), and at once when the
/// app's lifecycle state changes or the engine starts delivering — the
/// moments a process is most likely to be killed next.
final class RunLedger {
  RunLedger({
    required Directory directory,
    required this.runId,
    required this.engineId,
    required NativeRunInfo run,
    DateTime Function()? clock,
    Duration Function()? elapsed,
  }) : _directory = directory,
       _run = run,
       _clock = clock ?? DateTime.now,
       _startedAt = (clock ?? DateTime.now)(),
       _elapsed = elapsed ?? _monotonic();

  /// The least time between two writes for a change of route or trail, and
  /// so the most a killed run loses of its steps.
  static const writeInterval = Duration(milliseconds: 500);
  static const maxEngineFileBytes = 16 * 1024;
  static const _version = 1;

  final Directory _directory;
  final String runId;
  final String engineId;
  final NativeRunInfo _run;
  final DateTime Function() _clock;
  final DateTime _startedAt;

  /// Time that never jumps: a wall clock set back would hold up the writes.
  final Duration Function() _elapsed;
  NativeRunState Function() _state = NativeRunState.new;
  bool? _foreground;
  bool _delivers = false;
  Timer? _pending;
  Duration? _writtenAt;
  bool _writing = false;

  static Duration Function() _monotonic() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  bool get _strict =>
      _run.privacyProfile == CrashPrivacyProfile.regulatedStrict;

  File get _engineFile =>
      File('${_directory.path}/runs/$runId/engine-$engineId.json');

  /// Writes this engine's record now.
  void recordStart({bool? foreground}) {
    _foreground = foreground;
    _writeNow();
  }

  /// The run changed: writes what [state] answers now when the last write is
  /// [writeInterval] ago, and otherwise once that has passed. An overdue
  /// write is this call's own, whatever timer is set, because a timer never
  /// fires in a run that is stuck in microtasks.
  void update(NativeRunState Function() state) {
    _state = state;
    // A change [state] itself makes waits for the next one.
    if (_writing) return;
    final writtenAt = _writtenAt;
    final wait = writtenAt == null
        ? Duration.zero
        : writeInterval - (_elapsed() - writtenAt);
    if (wait <= Duration.zero) {
      _writeNow();
    } else {
      _pending ??= Timer(wait, _writeNow);
    }
  }

  /// A lifecycle change is written at once, with whatever state is pending.
  void setForeground(bool? foreground) {
    if (foreground == _foreground) return;
    _foreground = foreground;
    _writeNow();
  }

  /// This engine claims reports: it is the one that speaks for the run.
  void markDelivering() {
    if (_delivers) return;
    _delivers = true;
    _writeNow();
  }

  void _writeNow() {
    _pending?.cancel();
    _pending = null;
    _writtenAt = _elapsed();
    _writing = true;
    try {
      final file = _engineFile;
      file.parent.createSync(recursive: true);
      final temporary = File('${file.path}.tmp');
      // Not flushed to the disk: what the kernel holds survives the death of
      // the process, and this runs on the app's main thread.
      temporary.writeAsStringSync(_encode());
      temporary.renameSync(file.path);
    } catch (_) {
      // A ledger that cannot be written costs the next report its trail.
    } finally {
      _writing = false;
    }
  }

  String _encode() {
    final state = _state();
    final breadcrumbs = _strict
        ? <TypedBreadcrumb>[]
        : [...state.breadcrumbs.take(CrashEvent.maxBreadcrumbs)];
    while (true) {
      final drops = _strict
          ? const BreadcrumbDrops()
          : state.breadcrumbDrops +
                BreadcrumbDrops(
                  stepsDropped: state.breadcrumbs.length - breadcrumbs.length,
                );
      final encoded = jsonEncode({
        'version': _version,
        'sessionId': _run.sessionId,
        'app': _run.app.toJson(),
        'platform': _run.platform.toJson(),
        'delivers': _delivers,
        if (state.routeTemplate != null) 'routeTemplate': state.routeTemplate,
        if (_foreground != null) 'foreground': _foreground,
        'breadcrumbs': [for (final crumb in breadcrumbs) crumb.toJson()],
        if (!drops.isEmpty) 'breadcrumbDrops': drops.toJson(),
        if (!_strict && state.diagnostics.isNotEmpty)
          'diagnostics': state.diagnostics,
        'startedAtMs': _startedAt.toUtc().millisecondsSinceEpoch,
        'updatedAtMs': _clock().toUtc().millisecondsSinceEpoch,
      });
      if (utf8.encode(encoded).length <= maxEngineFileBytes ||
          breadcrumbs.isEmpty) {
        return encoded;
      }
      breadcrumbs.removeAt(0);
    }
  }

  /// Every run the ledger holds, this one marked current. A run of a debug
  /// build is not [NativeRecordedRun.reportable] unless [includeDebugBuilds].
  /// Unreadable files are skipped.
  List<NativeRecordedRun> readRuns({required bool includeDebugBuilds}) =>
      readRunLedger(
        _directory,
        currentRunId: runId,
        includeDebugBuilds: includeDebugBuilds,
      );

  /// Writes anything pending now, so that no write is left to come.
  void flush() {
    if (_pending != null) _writeNow();
  }
}

/// Reads the run ledger under [directory] (the `v1/` directory).
List<NativeRecordedRun> readRunLedger(
  Directory directory, {
  required String currentRunId,
  required bool includeDebugBuilds,
}) {
  final runsDirectory = Directory('${directory.path}/runs');
  if (!runsDirectory.existsSync()) return const [];
  final runs = <NativeRecordedRun>[];
  for (final entry in runsDirectory.listSync().whereType<Directory>()) {
    final run = _readRun(
      entry,
      currentRunId: currentRunId,
      includeDebugBuilds: includeDebugBuilds,
    );
    if (run != null) runs.add(run);
  }
  runs.sort((a, b) => a.startedAt.compareTo(b.startedAt));
  return List.unmodifiable(runs);
}

NativeRecordedRun? _readRun(
  Directory directory, {
  required String currentRunId,
  required bool includeDebugBuilds,
}) {
  try {
    final json = _readJson(File('${directory.path}/run.json'));
    if (json == null || json['version'] != 1) return null;
    final runId = json['runId'];
    final startedAtMs = json['startedAtMs'];
    if (runId is! String || startedAtMs is! int) return null;
    final pid = json['pid'];
    final appVersion = json['appVersion'];
    final appBuild = json['appBuild'];
    final debugBuild = json['debugBuild'];
    final engines = <NativeEngineRecord>[];
    for (final file in directory.listSync().whereType<File>()) {
      final name = file.uri.pathSegments.last;
      if (!name.startsWith('engine-') || !name.endsWith('.json')) continue;
      final engine = _readEngine(file);
      if (engine != null) engines.add(engine);
    }
    return NativeRecordedRun(
      runId: runId,
      startedAt: DateTime.fromMillisecondsSinceEpoch(startedAtMs, isUtc: true),
      pid: pid is int ? pid : null,
      appVersion: appVersion is String ? appVersion : null,
      appBuild: appBuild is String ? appBuild : null,
      isCurrent: runId == currentRunId,
      reportable: debugBuild != true || includeDebugBuilds,
      aliveAt: _readAlive(File('${directory.path}/alive.json')),
      engines: List.unmodifiable(engines),
    );
  } catch (_) {
    return null;
  }
}

/// The sign of life the native hang watch wrote last, or null when there is
/// none that reads, which costs only itself.
DateTime? _readAlive(File file) {
  try {
    final json = _readJson(file);
    return json?['version'] == 1 ? momentFromEpochMs(json!['aliveAtMs']) : null;
  } catch (_) {
    return null;
  }
}

NativeEngineRecord? _readEngine(File file) {
  try {
    final json = _readJson(file);
    if (json == null || json['version'] != 1) return null;
    final sessionId = json['sessionId'];
    if (sessionId is! String) return null;
    final routeTemplate = json['routeTemplate'];
    final foreground = json['foreground'];
    final written = json['breadcrumbs'] is List
        ? (json['breadcrumbs']! as List).take(CrashEvent.maxBreadcrumbs)
        : const <Object?>[];
    final breadcrumbs = List<TypedBreadcrumb>.unmodifiable(
      written.map(_readBreadcrumb).nonNulls,
    );
    return NativeEngineRecord(
      sessionId: sessionId,
      app: _readApp(json['app']),
      platform: _readPlatform(json['platform']),
      delivers: json['delivers'] == true,
      routeTemplate: routeTemplate is String ? routeTemplate : null,
      foreground: foreground is bool ? foreground : null,
      breadcrumbs: breadcrumbs,
      // A step that no longer reads (a 0.7.0 crumb) counts as dropped.
      breadcrumbDrops:
          _readDrops(json['breadcrumbDrops']) +
          BreadcrumbDrops(stepsDropped: written.length - breadcrumbs.length),
      diagnostics: _readDiagnostics(json['diagnostics']),
      startedAt: momentFromEpochMs(json['startedAtMs']),
      updatedAt: momentFromEpochMs(json['updatedAtMs']),
    );
  } catch (_) {
    return null;
  }
}

/// The app metadata an engine file holds, as `AppMetadata.toJson` wrote it,
/// checked by the protocol; throws for anything else.
AppMetadata _readApp(Object? value) {
  if (value case {
    'name': final String name,
    'version': final String version,
    'build': final String build,
    'release': final String release,
  }) {
    return AppMetadata(
      name: name,
      version: version,
      build: build,
      release: release,
    )..check();
  }
  throw const FormatException('Invalid app metadata');
}

/// The platform metadata an engine file holds, as `PlatformMetadata.toJson`
/// wrote it, checked by the protocol; throws for anything else.
PlatformMetadata _readPlatform(Object? value) {
  if (value case {
    'name': final String name,
    'osVersion': final String osVersion,
    'deviceClass': final String deviceClass,
  }) {
    return PlatformMetadata(
      platform: CrashPlatform.values.byName(name),
      osVersion: osVersion,
      deviceClass: deviceClass,
    )..check();
  }
  throw const FormatException('Invalid platform metadata');
}

/// One breadcrumb, as `TypedBreadcrumb.toJson` wrote it, or null when it no
/// longer reads or the protocol refuses it: a bad crumb costs only itself,
/// not the engine's record. A crumb of the shape before protocol v2 of a
/// breadcrumb (`occurredAt`, a fixed category and tags, written by
/// noticebird 0.7.0) does not read: a crash from such a run arrives with an
/// empty trail, each such step counted in its `breadcrumbDrops`. The engine
/// file keeps its `version` for it.
TypedBreadcrumb? _readBreadcrumb(Object? value) {
  try {
    if (value case {'at': final String at, 'message': final String message}) {
      final level = value['level'] as String?;
      final details = value['details'] as Map? ?? const {};
      return TypedBreadcrumb(
        at: DateTime.parse(at).toUtc(),
        message: message,
        action: value['action'] as String?,
        category: value['category'] as String?,
        level: level == null ? null : BreadcrumbLevel.values.byName(level),
        details: {
          for (final MapEntry(:key, :value) in details.entries)
            key as String: value as Object,
        },
      )..check();
    }
  } catch (_) {
    // Refused below.
  }
  return null;
}

/// The counts an engine file holds, as `BreadcrumbDrops.toJson` wrote them;
/// none for anything else, which costs only the counts.
BreadcrumbDrops _readDrops(Object? value) {
  if (value case {
    'detailsDropped': final int detailsDropped,
    'stepsDropped': final int stepsDropped,
  } when detailsDropped >= 0 && stepsDropped >= 0) {
    return BreadcrumbDrops(
      detailsDropped: detailsDropped,
      stepsDropped: stepsDropped,
    );
  }
  return const BreadcrumbDrops();
}

/// The groups of an engine file, by name; what is no group is skipped. Their
/// values are the client's to check.
Map<String, Map<String, Object?>> _readDiagnostics(Object? value) => {
  if (value is Map<String, Object?>)
    for (final MapEntry(key: name, value: group) in value.entries)
      if (group is Map<String, Object?>) name: group,
};

Map<String, Object?>? _readJson(File file) {
  if (!file.existsSync()) return null;
  final decoded = jsonDecode(file.readAsStringSync());
  return decoded is Map ? Map<String, Object?>.from(decoded) : null;
}
