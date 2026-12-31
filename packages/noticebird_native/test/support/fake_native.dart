import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noticebird_native/src/native_crash_capture.dart'
    show nativeEventChannelName, nativeMethodChannelName;

/// The native side, as far as the channels show it, with its storage in
/// [directory].
final class FakeNative {
  FakeNative(
    this.directory, {
    this.appVersion = '1.3.0',
    this.appBuild = '130',
  });

  /// The run every `start` answers.
  static final currentRunId = 'a' * 32;

  final Directory directory;

  /// The build each run is of.
  final String appVersion;
  final String appBuild;

  /// When the current run started, as its `run.json` says.
  int startedAtMs = 1790330400000;

  final calls = <MethodCall>[];

  /// The engines that started and did not stop since: while there is one, the
  /// main thread is watched.
  final watchedFor = <Object?>{};
  final inbox = <Map<String, Object?>>[];
  final settled = <(String, bool)>[];
  Object? claimReply;
  bool failStart = false;

  /// Holds the answer of a `start` until it completes.
  Completer<void>? startAnswers;
  bool throwOnClaim = false;
  MockStreamHandlerEventSink? arrivalSink;

  /// Answers until the test ends, on the native contract's channels unless
  /// the test names its own.
  void install([
    MethodChannel methods = const MethodChannel(nativeMethodChannelName),
    EventChannel arrivals = const EventChannel(nativeEventChannelName),
  ]) {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          ..setMockMethodCallHandler(methods, _handle)
          ..setMockStreamHandler(
            arrivals,
            MockStreamHandler.inline(
              onListen: (arguments, sink) {
                arrivalSink = sink;
              },
              onCancel: (arguments) {
                arrivalSink = null;
              },
            ),
          );
    addTearDown(() {
      messenger
        ..setMockMethodCallHandler(methods, null)
        ..setMockStreamHandler(arrivals, null);
    });
  }

  Future<Object?> _handle(MethodCall call) async {
    calls.add(call);
    final arguments = (call.arguments as Map?)?.cast<String, Object?>();
    switch (call.method) {
      case 'start':
        if (failStart) throw PlatformException(code: 'boom');
        watchedFor.add(arguments!['engineId']);
        // Native code records the run at registration, before any start.
        writeRun(currentRunId, startedAtMs);
        await startAnswers?.future;
        return {'runId': currentRunId, 'directory': directory.path};
      case 'claim':
        if (throwOnClaim) throw PlatformException(code: 'boom');
        if (claimReply != null) return claimReply;
        final max = arguments!['max']! as int;
        final claimed = inbox.take(max).toList();
        inbox.removeRange(0, claimed.length);
        return claimed;
      case 'settle':
        settled.add((
          arguments!['recordId']! as String,
          arguments['delivered']! as bool,
        ));
        return null;
      case 'stop':
        watchedFor.remove(arguments!['engineId']);
        return null;
    }
    return null;
  }

  void writeRun(
    String runId,
    int startedAtMs, {
    List<Map<String, Object?>> engines = const [],
  }) {
    final dir = _run(runId)..createSync(recursive: true);
    File('${dir.path}/run.json').writeAsStringSync(
      jsonEncode({
        'version': 1,
        'runId': runId,
        'pid': 411,
        'startedAtMs': startedAtMs,
        'appVersion': appVersion,
        'appBuild': appBuild,
        'debugBuild': false,
      }),
    );
    for (final (index, engine) in engines.indexed) {
      File(
        '${dir.path}/engine-$index.json',
      ).writeAsStringSync(jsonEncode(engine));
    }
  }

  /// Ends the current run as a kill does: its files stay as they are at this
  /// moment, as those of the earlier run [runId], and nothing the current run
  /// still writes reaches them.
  void endCurrentRunAs(String runId, {required int startedAtMs}) {
    _run(currentRunId).renameSync(_run(runId).path);
    writeRun(runId, startedAtMs);
  }

  Directory _run(String runId) => Directory('${directory.path}/runs/$runId');
}
