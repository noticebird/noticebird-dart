// NoticebirdFlutter.start against fake platforms and a fake HTTP client: what
// it wires (the client on the facade, the app's version, the default stores,
// the handlers, the breadcrumb hook, memory pressure in the trail, the
// dependency of an error, delivery when the connection returns), a key that cannot work, a background start,
// and close.

import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus_platform_interface/connectivity_plus_platform_interface.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:noticebird_flutter/feedback.dart';
import 'package:noticebird_flutter/noticebird_flutter.dart';

import 'support/fake_platforms.dart';

const _key = 'noticebird_pk_example00000000000000000';
final _api = Uri.parse('https://api.example.com/noticebird');
final _stack = StackTrace.fromString('#0 A.b (package:app/a.dart:1:1)');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;
  late FakeConnectivity connectivity;
  late List<http.Request> requests;
  late bool offline;
  late http.Client httpClient;
  NoticebirdFlutter? started;

  setUp(() async {
    support = await Directory.systemTemp.createTemp('noticebird_flutter_');
    connectivity = installFakePlatforms(supportPath: support.path);
    requests = [];
    offline = false;
    httpClient = MockClient((request) async {
      if (offline) throw const SocketException('offline');
      requests.add(request);
      return request.url.path.endsWith('/v1/feedback')
          ? http.Response(
              jsonEncode({
                'ticket': {'number': 1, 'display': 'FB-1'},
              }),
              201,
            )
          : http.Response('', 202);
    });
  });

  tearDown(() async {
    started?.close();
    started = null;
    await support.delete(recursive: true);
  });

  Future<NoticebirdFlutter> start({
    Uri? apiUrl,
    String? publishableKey = _key,
    bool uploadCrashes = true,
    bool background = false,
  }) async => started = await NoticebirdFlutter.start(
    apiUrl: apiUrl ?? _api,
    publishableKey: publishableKey,
    appName: 'example_app',
    httpClient: httpClient,
    uploadCrashes: uploadCrashes,
    background: background,
  );

  List<Map<String, Object?>> envelopes() => [
    for (final request in requests)
      if (request.url.path.endsWith('/v1/envelope'))
        jsonDecode(request.body) as Map<String, Object?>,
  ];

  /// Waits for [envelopes] to hold [count]: the flush a trigger starts
  /// reads the store from disk, which takes longer than the event queue on
  /// a busy machine. Bounded, so a flush that never comes fails the test.
  Future<void> envelopesReach(int count) async {
    for (var tries = 0; tries < 200; tries++) {
      await pumpEventQueue();
      if (envelopes().length >= count) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('attaches a client named after the app and its installed '
      'build', () async {
    final noticebird = await start();

    expect(Noticebird.instance, same(noticebird.client));
    await Noticebird.captureException(StateError('boom'), _stack);

    expect(envelopes().single['app'], {
      'name': 'example_app',
      'version': '2.4.0',
      'build': '17',
      'release': 'example_app@2.4.0+17',
    });
  });

  test('a second start answers the running one', () async {
    final first = await start();
    expect(await start(), same(first));
  });

  test('two starts at once start one client', () async {
    final flutterHandler = FlutterError.onError;
    final [first, second] = await Future.wait([start(), start()]);

    expect(second, same(first));
    first.close();
    expect(FlutterError.onError, same(flutterHandler));
  });

  test('an argument no start can work with throws, with a key or '
      'without', () async {
    for (final key in [_key, '']) {
      await expectLater(
        NoticebirdFlutter.start(
          apiUrl: _api,
          publishableKey: key,
          appName: 'example_app',
          httpClient: httpClient,
          breadcrumbBuffer: 0,
        ),
        throwsArgumentError,
      );
    }
    // A failed start is no start: the next one starts.
    expect(await start(), isA<NoticebirdFlutter>());
  });

  test('a connection stream that fails costs the start nothing', () async {
    await start();
    connectivity.changes.addError(StateError('plugin'));
    await pumpEventQueue();
    expect(Noticebird.instance, isNotNull);
  });

  test('keeps an event that did not get through, and sends it when the '
      'connection returns', () async {
    await start();
    offline = true;
    await Noticebird.captureException(StateError('boom'), _stack);

    offline = false;
    connectivity.changes.add(const [ConnectivityResult.wifi]);
    await envelopesReach(1);

    expect(envelopes(), hasLength(1));
    expect(Noticebird.instance!.pendingCount, 0);
  });

  test('keeps an event and a feedback report in the support directory for '
      'the next start, which sends the event, and keeps the report until it '
      'is due', () async {
    final first = await start();
    offline = true;
    await Noticebird.captureException(StateError('boom'), _stack);
    expect(
      await Noticebird.captureFeedback(kind: FeedbackKind.bug, message: 'x'),
      isA<FeedbackQueued>(),
    );
    first.close();

    offline = false;
    final settled = <FeedbackSettled>[];
    started = await NoticebirdFlutter.start(
      apiUrl: _api,
      publishableKey: _key,
      appName: 'example_app',
      httpClient: httpClient,
      onFeedbackSettled: settled.add,
    );
    await envelopesReach(1);

    expect(envelopes(), hasLength(1));
    expect(requests.where((r) => r.url.path.endsWith('/v1/feedback')), isEmpty);
    // The report is due after its backoff, not at once.
    expect(await Noticebird.pendingFeedbackCount, 1);
  });

  test('sends what waits when the app comes back to the foreground', () async {
    await start();
    offline = true;
    await Noticebird.captureException(StateError('boom'), _stack);
    offline = false;

    final binding = TestWidgetsFlutterBinding.instance;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await envelopesReach(1);

    expect(envelopes(), hasLength(1));
  });

  test('regulatedStrict keeps no default store, and refuses an unencrypted '
      'one', () async {
    started = await NoticebirdFlutter.start(
      apiUrl: _api,
      publishableKey: _key,
      appName: 'example_app',
      httpClient: httpClient,
      privacyProfile: CrashPrivacyProfile.regulatedStrict,
    );
    offline = true;
    await Noticebird.captureException(StateError('boom'), _stack);
    expect(Directory('${support.path}/noticebird').existsSync(), isFalse);
    started!.close();
    started = null;

    await expectLater(
      NoticebirdFlutter.start(
        apiUrl: _api,
        publishableKey: _key,
        appName: 'example_app',
        httpClient: httpClient,
        privacyProfile: CrashPrivacyProfile.regulatedStrict,
        crashStore: FileCrashOfflineStore(support),
      ),
      throwsArgumentError,
    );
  });

  test('a UI start delivers native reports of earlier runs, a background '
      'start does not', () async {
    final collector = _Collector();
    final noticebird = await NoticebirdFlutter.start(
      apiUrl: _api,
      publishableKey: _key,
      appName: 'example_app',
      httpClient: httpClient,
      nativeCrashes: collector,
      background: true,
    );
    await pumpEventQueue();
    expect(collector.claims, 0);
    noticebird.close();

    started = await NoticebirdFlutter.start(
      apiUrl: _api,
      publishableKey: _key,
      appName: 'example_app',
      httpClient: httpClient,
      nativeCrashes: collector,
    );
    await pumpEventQueue();
    expect(collector.claims, 1);
  });

  test('a connection that goes away flushes nothing', () async {
    await start();
    requests.clear();
    connectivity.changes.add(const [ConnectivityResult.none]);
    await pumpEventQueue();
    expect(requests, isEmpty);
  });

  test('sends feedback with the platform\'s locale, also with crash uploads '
      'off, and no diagnostics of its own', () async {
    await start(uploadCrashes: false);

    expect(
      (await Noticebird.captureException(StateError('boom'), _stack))?.outcome,
      CaptureOutcome.discarded,
    );
    final outcome = await Noticebird.captureFeedback(
      kind: FeedbackKind.bug,
      message: 'It broke',
    );

    expect(outcome, isA<FeedbackDelivered>());
    final report =
        jsonDecode(
              requests
                  .singleWhere((r) => r.url.path.endsWith('/v1/feedback'))
                  .body,
            )
            as Map<String, Object?>;
    expect(report, isNot(contains('diagnostics')));
    expect(
      (report['platform']! as Map)['locale'],
      WidgetsBindingLocale.languageTag,
    );
  });

  test('without an API URL, with one it cannot send to, or without a usable '
      'key, the client uploads nothing and sends no feedback', () async {
    for (final (index, noApi) in <Future<NoticebirdFlutter> Function()>[
      () => NoticebirdFlutter.start(
        appName: 'example_app',
        publishableKey: _key,
        httpClient: httpClient,
      ),
      () => start(publishableKey: null),
      () => start(publishableKey: ' '),
      () => start(publishableKey: 'noticebird_sk_secret0000000000'),
      () => start(apiUrl: Uri.parse('https://api.example.com/v1/envelope')),
    ].indexed) {
      started = await noApi();

      expect(
        (await Noticebird.captureException(
          StateError('boom'),
          _stack,
        ))?.outcome,
        CaptureOutcome.discarded,
        reason: 'start $index',
      );
      expect(
        await Noticebird.captureFeedback(kind: FeedbackKind.bug, message: 'x'),
        const FeedbackDisabled(),
        reason: 'start $index',
      );
      started!.close();
    }
    expect(requests, isEmpty);
  });

  test('sends to the routes below the API URL', () async {
    await start();
    await Noticebird.captureException(StateError('boom'), _stack);
    await Noticebird.captureFeedback(kind: FeedbackKind.bug, message: 'x');

    expect(
      [for (final request in requests) request.url.toString()],
      containsAll([
        'https://api.example.com/noticebird/v1/envelope',
        'https://api.example.com/noticebird/v1/feedback',
      ]),
    );
  });

  test('a background start keeps no store and flushes nothing by '
      'itself', () async {
    await start(background: true);
    offline = true;
    await Noticebird.captureException(StateError('boom'), _stack);

    expect(Directory('${support.path}/noticebird').existsSync(), isFalse);
    offline = false;
    connectivity.changes.add(const [ConnectivityResult.wifi]);
    await pumpEventQueue();
    expect(envelopes(), isEmpty);
    expect(Noticebird.instance!.pendingCount, 1);
  });

  test('close puts back the handlers it found, and detaches the '
      'client', () async {
    final flutterHandler = FlutterError.onError;
    final platformHandler = PlatformDispatcher.instance.onError;
    final noticebird = await start();
    expect(FlutterError.onError, isNot(same(flutterHandler)));
    expect(PlatformDispatcher.instance.onError, isNot(same(platformHandler)));

    noticebird.close();
    noticebird.close();

    expect(FlutterError.onError, same(flutterHandler));
    expect(PlatformDispatcher.instance.onError, same(platformHandler));
    expect(Noticebird.instance, isNull);
    expect(await start(), isNot(same(noticebird)));
  });

  test('beforeBreadcrumb and the feedback context reach the client the '
      'start makes', () async {
    started = await NoticebirdFlutter.start(
      apiUrl: _api,
      publishableKey: _key,
      appName: 'example_app',
      httpClient: httpClient,
      beforeBreadcrumb: (step) => step.category == 'noise' ? null : step,
      feedbackContextDiagnostics: () => {
        'sync': {'pending': 2},
      },
    );
    Noticebird.addBreadcrumb('Ticked', category: 'noise');
    Noticebird.addBreadcrumb('List opened', category: 'ui');

    await Noticebird.captureFeedback(kind: FeedbackKind.bug, message: 'x');

    final report =
        jsonDecode(
              requests
                  .singleWhere((r) => r.url.path.endsWith('/v1/feedback'))
                  .body,
            )
            as Map<String, Object?>;
    expect(
      [for (final step in report['trail']! as List) (step as Map)['message']],
      ['List opened'],
    );
    expect((report['diagnostics']! as Map)['sync'], {'pending': 2});
  });

  test('the feedback context goes with a native crash with '
      'crashDiagnostics only', () async {
    Future<Map<String, Object?>> handedOver({bool? setting}) async {
      final collector = _Collector();
      Map<String, Map<String, Object?>> context() => {
        'sync': {'pending': 2},
      };
      started = setting == null
          ? await NoticebirdFlutter.start(
              appName: 'example_app',
              nativeCrashes: collector,
              feedbackContextDiagnostics: context,
            )
          : await NoticebirdFlutter.start(
              appName: 'example_app',
              nativeCrashes: collector,
              crashDiagnostics: setting,
              feedbackContextDiagnostics: context,
            );
      Noticebird.addBreadcrumb('List opened');
      started!.close();
      return collector.state!().diagnostics;
    }

    expect(await handedOver(), isEmpty);
    expect(await handedOver(setting: true), {
      'sync': {'pending': 2},
    });
  });

  test('a Dart error names the app\'s packages, and carries the feedback '
      'context with crashDiagnostics only', () async {
    Future<Map<String, Object?>> sent({
      Set<String>? appPackages,
      bool? crashDiagnostics,
    }) async {
      requests.clear();
      Map<String, Map<String, Object?>> context() => {
        'sync': {'pending': 2},
      };
      started = crashDiagnostics == null
          ? await NoticebirdFlutter.start(
              appName: 'example_app',
              apiUrl: _api,
              publishableKey: _key,
              httpClient: httpClient,
              feedbackContextDiagnostics: context,
            )
          : await NoticebirdFlutter.start(
              appName: 'example_app',
              apiUrl: _api,
              publishableKey: _key,
              httpClient: httpClient,
              appPackages: appPackages,
              crashDiagnostics: crashDiagnostics,
              feedbackContextDiagnostics: context,
            );
      await Noticebird.captureException(StateError('boom'), _stack);
      started!.close();
      return envelopes().single;
    }

    final plain = await sent();
    expect(plain['exception'], isNot(contains('appPackages')));
    expect(plain, isNot(contains('diagnostics')));

    final full = await sent(
      appPackages: {'app_sync', 'app'},
      crashDiagnostics: true,
    );
    expect((full['exception']! as Map)['appPackages'], ['app', 'app_sync']);
    expect(full['diagnostics'], {
      'sync': {'pending': 2},
    });
  });

  test('memory pressure reaches the trail an event carries, and stops at '
      'close', () async {
    final noticebird = await start();
    TestWidgetsFlutterBinding.instance.handleMemoryPressure();
    await Noticebird.captureException(StateError('boom'), _stack);

    expect(envelopes().single['breadcrumbs'], [
      {
        'at': isA<String>(),
        'message': 'The system reported memory pressure',
        'action': 'memory_pressure',
        'category': 'system',
        'level': 'warning',
      },
    ]);

    noticebird.close();
    TestWidgetsFlutterBinding.instance.handleMemoryPressure();
    expect(noticebird.client.recentBreadcrumbs, hasLength(1));
  });

  test('a background start records memory pressure too', () async {
    final noticebird = await start(background: true);
    TestWidgetsFlutterBinding.instance.handleMemoryPressure();

    expect(
      noticebird.client.recentBreadcrumbs.single.action,
      'memory_pressure',
    );
  });

  test('dependencyOf reaches the client the start makes', () async {
    started = await NoticebirdFlutter.start(
      apiUrl: _api,
      publishableKey: _key,
      appName: 'example_app',
      httpClient: httpClient,
      dependencyOf: (error) => error is SocketException
          ? const CrashDependency(
              name: 'database',
              failure: DependencyFailure.connection,
            )
          : null,
    );

    await Noticebird.captureException(const SocketException('refused'), _stack);

    expect(envelopes().single['dependency'], {
      'name': 'database',
      'failure': 'connection',
    });
  });

  test('a handler the host set after the start stays at close', () async {
    final noticebird = await start();
    void mine(FlutterErrorDetails _) {}
    final previous = FlutterError.onError;
    FlutterError.onError = mine;
    addTearDown(() => FlutterError.onError = previous);

    noticebird.close();

    expect(FlutterError.onError, same(mine));
  });

  test('reportZoneError reports a fatal event to the started client', () async {
    await start();
    final presented = <FlutterErrorDetails>[];
    final present = FlutterError.presentError;
    FlutterError.presentError = presented.add;
    addTearDown(() => FlutterError.presentError = present);

    NoticebirdFlutter.reportZoneError(StateError('zone'), _stack);
    await pumpEventQueue();

    expect(envelopes().single['severity'], 'fatal');
    expect(presented.single.exception, isA<StateError>());
  });
}

/// The locale a test binding reports, as a language tag.
abstract final class WidgetsBindingLocale {
  static String get languageTag => TestWidgetsFlutterBinding
      .instance
      .platformDispatcher
      .locale
      .toLanguageTag();
}

final class _Collector implements NativeCrashCollector {
  int claims = 0;
  NativeRunState Function()? state;

  @override
  Future<void> start(NativeRunInfo run) async {}

  @override
  void update(NativeRunState Function() state) => this.state = state;

  @override
  Stream<NativeCrashBatch> claimed({int max = 10}) {
    claims++;
    return const Stream.empty();
  }

  @override
  Future<void> settle(String recordId, {required bool delivered}) async {}

  @override
  Future<void> stop() async {}
}
