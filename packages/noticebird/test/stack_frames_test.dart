import 'package:noticebird/noticebird.dart';
import 'package:noticebird/testing.dart';
import 'package:test/test.dart';

import 'support/privacy_matches.dart';

/// The frames of a Dart trace an event keeps: every one of a package, the
/// closures and the constructors included, whose names hold a space.
void main() {
  late NoticebirdRecorder recorder;

  setUp(() => recorder = NoticebirdRecorder());
  tearDown(() => recorder.close());

  Future<String> sent(StackTrace stack) async {
    await recorder.client.captureException(StateError('failed'), stack);
    final event = recorder.events.last;
    expect(privacyMatches(event), isEmpty);
    return (event['exception']! as Map)['stackTrace'] as String;
  }

  test('a closure and a constructor of a VM trace are kept', () async {
    expect(
      await sent(
        StackTrace.fromString(
          '#0      AuthRepository.login (package:app/auth_repository.dart:31:7)\n'
          '<asynchronous suspension>\n'
          '#1      AuthBloc._onLogin.<anonymous closure> (package:app/auth_bloc.dart:58:22)\n'
          '<asynchronous suspension>\n'
          '#2      new Session (package:app/session.dart:12:5)\n'
          '#3      new Session.of.<anonymous closure>.<anonymous closure> (package:app/session.dart:20)\n'
          '#4      main.<anonymous closure>.start (package:app/main.dart:9:3)\n'
          '#5      _rootRunUnary (dart:async/zone.dart:1538:47)\n'
          '#6      new Future.<anonymous closure> (dart:async/future.dart:260:37)\n'
          '#7      Bloc.on.<anonymous closure>.handleEvent (package:bloc/src/bloc.dart:229:13)',
        ),
      ),
      '#0 AuthRepository.login (package:app/auth_repository.dart:31:7)\n'
      '#1 AuthBloc._onLogin.<anonymous closure> (package:app/auth_bloc.dart:58:22)\n'
      '#2 new Session (package:app/session.dart:12:5)\n'
      '#3 new Session.of.<anonymous closure>.<anonymous closure> (package:app/session.dart:20)\n'
      '#4 main.<anonymous closure>.start (package:app/main.dart:9:3)\n'
      '#7 Bloc.on.<anonymous closure>.handleEvent (package:bloc/src/bloc.dart:229:13)',
    );
  });

  test('the trace of a real error keeps every frame it has of a '
      'package', () async {
    late StackTrace trace;
    try {
      // Its frames of this file are no package's; the client's own are.
      NoticebirdConfig(
        privacyProfile: CrashPrivacyProfile.privacyDefault,
        app: NoticebirdRecorder.app,
        maxPendingEvents: -1,
      );
    } on ArgumentError catch (_, stack) {
      trace = stack;
    }
    final frames = (await sent(trace)).split('\n');
    expect(
      frames.first,
      matches(
        r'^#0 new NoticebirdConfig \(package:noticebird/.*\.dart:\d+:\d+\)$',
      ),
    );
    expect(
      frames,
      hasLength(
        '$trace'.split('\n').where((line) => line.contains('(package:')).length,
      ),
    );
  });

  test('a constructor of a friendly trace is kept', () async {
    expect(
      await sent(
        StackTrace.fromString(
          'package:app/session.dart 12:5   new Session\n'
          'package:app/session.dart 20:3   new Session.of.<fn>\n'
          'package:app/auth_bloc.dart 58   AuthBloc._onLogin.<fn>\n'
          'dart:async/future.dart 260:37   new Future.<fn>',
        ),
      ),
      '#0 new Session (package:app/session.dart:12:5)\n'
      '#1 new Session.of.<fn> (package:app/session.dart:20:3)\n'
      '#2 AuthBloc._onLogin.<fn> (package:app/auth_bloc.dart:58)',
    );
  });

  test('a name with a credential word keeps its words', () async {
    expect(
      await sent(
        StackTrace.fromString(
          '#0      new ApiToken (package:app/a.dart:1:2)\n'
          '#1      refreshToken.<anonymous closure> (package:app/b.dart:3:4)\n'
          '#2      new Bearer.<anonymous closure>.token (package:app/c.dart:5:6)\n'
          '#3      new Password.of.<anonymous closure> (package:app/d.dart:7:8)\n'
          'package:app/e.dart 9:10  new Secret',
        ),
      ),
      '#0 new ApiToken_ (package:app/a.dart:1:2)\n'
      '#1 refreshToken.<anonymous closure> (package:app/b.dart:3:4)\n'
      '#2 new Bearer.<anonymous closure>.token_ (package:app/c.dart:5:6)\n'
      '#3 new Password.of.<anonymous closure> (package:app/d.dart:7:8)\n'
      '#4 new Secret_ (package:app/e.dart:9:10)',
    );
  });

  test('50 frames are kept, and past them only what an error is grouped '
      'by', () async {
    String stack(int closures, int methods) => [
      for (var i = 0; i < closures; i++)
        '#$i walk.<anonymous closure>.visit (package:app/walk.dart:${i + 1}:1)',
      for (var i = 0; i < methods; i++)
        '#${closures + i} Step$i.run (package:app/step.dart:${i + 1}:1)',
    ].join('\n');

    Future<List<String>> functions(int closures, int methods) async => [
      for (final frame in (await sent(
        StackTrace.fromString(stack(closures, methods)),
      )).split('\n'))
        frame.split(' ')[1],
    ];

    const closure = 'walk.<anonymous';
    expect(await functions(60, 0), List.filled(50, closure));
    expect(await functions(20, 60), [
      ...List.filled(20, closure),
      for (var i = 0; i < 30; i++) 'Step$i.run',
    ]);
    expect(await functions(60, 20), [
      ...List.filled(50, closure),
      for (var i = 0; i < 8; i++) 'Step$i.run',
    ]);
    expect(await functions(45, 20), [
      ...List.filled(45, closure),
      for (var i = 0; i < 8; i++) 'Step$i.run',
    ]);
  });

  test('prose where a name should be makes no frame', () async {
    expect(
      await sent(
        StackTrace.fromString(
          '#0      Jane said hello (package:app/a.dart:1:2)\n'
          '#1      new Jane Doe (package:app/a.dart:1:2)\n'
          '#2      A.b closure> (package:app/a.dart:1:2)\n'
          'package:app/a.dart 1:2  Jane Doe\n'
          '#3      A.b (package:app/a.dart:1:2)',
        ),
      ),
      '#3 A.b (package:app/a.dart:1:2)',
    );
  });

  test('a line far past any frame is none, and costs time in step with its '
      'length', () async {
    const closure = '.<anonymous closure>';
    Future<int> microseconds(int times) async {
      final stack = StackTrace.fromString(
        [
          '#0 ${'a' * times} (package:app/a.dart:1:2)',
          '#0 new ${'a' * times}',
          '#0 ${'a ' * times}',
          '#0 new ${' ' * times}x',
          '#0 a${closure * (times ~/ closure.length)}',
          '#0 a${'<anonymous ' * (times ~/ 11)}(package:app/a.dart:1:2)',
          '#0 a${closure * (times ~/ closure.length)} (package:app/a.dart',
          'package:app/a.dart 1:2 new ${'a.' * times} b',
          'package:app/a.dart 1:2 ${'new ' * times}',
        ].join('\n'),
      );
      final watch = Stopwatch()..start();
      expect(await sent(stack), '<no-app-frames>');
      return watch.elapsedMicroseconds;
    }

    await microseconds(20000); // warm
    final short = await microseconds(20000);
    // Ten times the length; a quadratic pattern would take a hundred times.
    expect(await microseconds(200000), lessThan(40 * short + 200000));
  });
}
