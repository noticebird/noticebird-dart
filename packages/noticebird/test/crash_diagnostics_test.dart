import 'dart:async';
import 'dart:convert';

import 'package:noticebird/feedback.dart';
import 'package:noticebird/noticebird.dart';
import 'package:noticebird/testing.dart';
import 'package:test/test.dart';

/// The app's own groups with a Dart error ([NoticebirdConfig.crashDiagnostics]):
/// when the app is asked for them, and that asking never costs the report.
void main() {
  late RecordingCrashTransport transport;
  var now = DateTime.utc(2026, 12, 31, 10);

  NoticebirdClient client({
    required Map<String, Map<String, Object?>> Function() groups,
    bool crashDiagnostics = true,
    CrashPrivacyProfile profile = CrashPrivacyProfile.privacyDefault,
    bool Function(Object error)? shouldCapture,
    String sessionId = 'random_session_123456',
    bool sends = true,
  }) => NoticebirdClient(
    config: NoticebirdConfig(
      privacyProfile: profile,
      app: NoticebirdRecorder.app,
      platform: NoticebirdRecorder.platform,
      sessionIdFactory: () => sessionId,
      shouldCapture: shouldCapture,
      crashDiagnostics: crashDiagnostics,
      feedback: FeedbackConfig(contextDiagnostics: groups),
    ),
    transport: sends ? transport : null,
    clock: () => now,
  );

  final stack = StackTrace.fromString('#0 A.b (package:app/a.dart:1:1)');

  setUp(() {
    now = DateTime.utc(2026, 12, 31, 10);
    transport = RecordingCrashTransport();
  });

  test('an error carries the groups as they are when it is captured, by a '
      'report\'s rules within 4 KiB', () async {
    var pending = 1;
    final reporter = client(
      groups: () => {
        'sync': {'pending': pending, 'note': 'a note in words'},
      },
    );
    pending = 2;
    await reporter.captureException(StateError('a'), stack);
    expect(transport.events.single['diagnostics'], {
      'sync': {'pending': 2},
      'noticebird': {'dropped_values': 1},
    });

    await client(
      groups: () => {
        for (var group = 0; group < 4; group++)
          'g$group': {for (var i = 0; i < 32; i++) 'k$i': 'v' * 40},
      },
    ).captureException(StateError('b'), stack);
    final large = transport.events.last['diagnostics']! as Map;
    expect(large.keys, ['g0', 'g1', 'noticebird']);
    expect(
      utf8.encode(jsonEncode(large)).length,
      lessThanOrEqualTo(CrashEvent.maxDiagnosticsBytes),
    );
  });

  group('the app is asked', () {
    late int asked;
    Map<String, Map<String, Object?>> groups() {
      asked++;
      return {
        'sync': {'pending': asked},
      };
    }

    setUp(() => asked = 0);

    test('once for each event that goes, not for a repeat of one', () async {
      final reporter = client(groups: groups);
      for (var i = 0; i < 3; i++) {
        await reporter.captureException(StateError('a'), stack);
      }
      expect(asked, 1);
      await reporter.captureException(ArgumentError('b'), stack);
      expect(asked, 2);
      expect(transport.events, hasLength(2));
    });

    test('not for an error the filter declines, an event the protocol refuses '
        'or a client that sends nothing', () async {
      for (final (reporter, outcome) in [
        (
          client(groups: groups, shouldCapture: (_) => false),
          CaptureOutcome.ignored,
        ),
        (client(groups: groups, sessionId: 'x'), CaptureOutcome.dropped),
        (client(groups: groups, sends: false), CaptureOutcome.discarded),
      ]) {
        final result = await reporter.captureException(StateError('a'), stack);
        expect(result.outcome, outcome);
      }
      expect(asked, 0);
    });

    test('not by default, and not under regulatedStrict', () async {
      for (final reporter in [
        client(groups: groups, crashDiagnostics: false),
        client(groups: groups, profile: CrashPrivacyProfile.regulatedStrict),
      ]) {
        await reporter.captureException(StateError('a'), stack);
        expect(transport.events.last, isNot(contains('diagnostics')));
      }
      expect(transport.events, hasLength(2));
      expect(asked, 0);
    });

    test('not for the steps of a live debug session', () async {
      final reporter = client(groups: groups)
        ..startLiveDebugSession(
          sessionId: 'live',
          expiresAt: now.add(const Duration(minutes: 5)),
        )
        ..addBreadcrumb('List opened');
      await pumpEventQueue();
      expect(
        (transport.events.single['exception']! as Map)['type'],
        'LiveBreadcrumbSync',
      );
      expect(transport.events.single, isNot(contains('diagnostics')));
      expect(asked, 0);
      await reporter.captureException(StateError('a'), stack);
      expect(transport.events.last['diagnostics'], isNotNull);
    });
  });

  group('the report goes', () {
    test('without groups when the callback throws', () async {
      final failing = <Map<String, Map<String, Object?>> Function()>[
        () => throw StateError('observer gone'),
        () => throw StackOverflowError(),
        // Throws as it is read.
        () => {'sync': _Unreadable()},
        () => {
          'sync': {'at': _BrokenDate()},
        },
      ];
      for (final groups in failing) {
        final result = await client(
          groups: groups,
        ).captureException(StateError('a'), stack);
        expect(result.outcome, CaptureOutcome.sent);
        expect(transport.events.last, isNot(contains('diagnostics')));
      }
    });

    test('as it was before the callback, however long that takes and whatever '
        'it does to the client', () async {
      late final NoticebirdClient reporter;
      reporter = client(
        groups: () {
          now = now.add(const Duration(minutes: 3));
          reporter
            ..addBreadcrumb('Asked')
            ..setRouteTemplate('/elsewhere')
            ..setUserId(null);
          return {
            'sync': {'pending': 1},
          };
        },
      );
      reporter
        ..addBreadcrumb('List opened')
        ..setRouteTemplate('/lists/:listId')
        ..setUserId('user_abc123');
      await reporter.captureException(StateError('a'), stack);

      final event = transport.events.single;
      expect(event['occurredAt'], '2026-12-31T10:00:00.000Z');
      expect(event['routeTemplate'], '/lists/:listId');
      expect(event['user'], {'id': 'user_abc123'});
      expect(_messages(event), ['List opened']);
      expect(event['diagnostics'], isNotNull);

      // The step it recorded is not lost: the next event has it.
      await reporter.captureException(ArgumentError('b'), stack);
      expect(_messages(transport.events.last).first, 'Asked');
    });

    test('once when the callback reports an error itself', () async {
      var asked = 0;
      late final NoticebirdClient reporter;
      reporter = client(
        groups: () {
          asked++;
          reporter
            ..captureException(StateError('the same'), stack)
            ..captureException(ArgumentError('its own'), stack);
          return {
            'sync': {'pending': 1},
          };
        },
      );
      final result = await reporter.captureException(StateError('a'), stack);
      expect(result.outcome, CaptureOutcome.sent);
      expect(asked, 1);

      final (inner, outer) = switch (transport.events) {
        [final inner, final outer] => (inner, outer),
        final other => fail('two events, not ${other.length}'),
      };
      expect((inner['exception']! as Map)['type'], 'ArgumentError');
      expect(inner, isNot(contains('diagnostics')));
      expect(outer['eventId'], result.eventId);
      expect(outer['diagnostics'], isNotNull);
    });

    test(
      'once in a live debug session, where nothing is deduplicated',
      () async {
        late final NoticebirdClient reporter;
        reporter =
            client(
              groups: () {
                reporter.captureException(StateError('a'), stack);
                return const {};
              },
            )..startLiveDebugSession(
              sessionId: 'live',
              expiresAt: now.add(const Duration(minutes: 5)),
            );
        await reporter.captureException(StateError('a'), stack);
        expect(transport.events, hasLength(2));
      },
    );
  });

  group('work the callback starts', () {
    test('is the app\'s to wait for, a failure too', () async {
      for (final crashDiagnostics in [false, true]) {
        Future<int> open() async {
          await pumpEventQueue();
          throw StateError('no database');
        }

        late final ready = open();
        final reporter = client(
          groups: () {
            // The first to touch it, so it is opened in here.
            ready.ignore();
            return const {};
          },
          crashDiagnostics: crashDiagnostics,
        )..feedbackMoment();
        await reporter.captureException(ArgumentError('a'), stack);
        final waited = () async {
          try {
            return await ready;
          } catch (error) {
            return error;
          }
        }();
        expect(
          await Future.any([
            waited,
            Future.delayed(const Duration(seconds: 1), () => 'waits for ever'),
          ]),
          isStateError,
        );
      }
    });

    /// The errors that reach the handler of an app that captures what nothing
    /// caught, when an error is captured in a live debug session, where a
    /// repeat goes too.
    Future<List<Object>> uncaughtIn(
      Map<String, Map<String, Object?>> Function(NoticebirdClient reporter)
      groups,
    ) async {
      final uncaught = <Object>[];
      late final NoticebirdClient reporter;
      reporter = client(groups: () => groups(reporter));
      late final Zone app;
      await runZonedGuarded(
        () async {
          app = Zone.current;
          reporter.startLiveDebugSession(
            sessionId: 'live',
            expiresAt: now.add(const Duration(minutes: 5)),
          );
          await reporter.captureException(ArgumentError('a'), stack);
          await pumpEventQueue();
        },
        (error, stackTrace) {
          uncaught.add(error);
          // In the app's zone, so the handler gets what this leaves behind
          // too, as `PlatformDispatcher.onError` does.
          app.run(() => reporter.captureException(error, stackTrace));
        },
      );
      return uncaught;
    }

    /// The type of each event sent, and whether it carries groups.
    List<(Object?, bool)> sent() => [
      for (final event in transport.events)
        (
          (event['exception']! as Map)['type'],
          event.containsKey('diagnostics'),
        ),
    ];

    test('and does not catch an error of reaches the app\'s own handler, whose '
        'report does not go round', () async {
      var asked = 0;
      final uncaught = await uncaughtIn((_) {
        // Bounded, so a loop fails the test and does not hang it.
        if (++asked < 9) Future<void>.error('left behind', stack);
        return {
          'sync': {'pending': 1},
        };
      });
      expect(uncaught, ['left behind', 'left behind']);
      expect(asked, 2);
      expect(sent(), [
        ('ArgumentError', true),
        ('String', true),
        ('String', false),
      ]);
    });

    test('and reports an error itself, later, does not go round', () async {
      var asked = 0;
      await uncaughtIn((reporter) {
        if (++asked < 9) {
          Future<void>.delayed(Duration.zero, () {
            reporter.captureException(StateError('later'), stack);
          });
        }
        return {
          'sync': {'pending': 1},
        };
      });
      expect(asked, 2);
      expect(sent(), [
        ('ArgumentError', true),
        ('StateError', true),
        ('StateError', false),
      ]);
    });
  });

  test('a repeat in a live debug session goes without groups until the window '
      'is over', () async {
    var asked = 0;
    final reporter =
        client(
          groups: () => {
            'sync': {'pending': ++asked},
          },
        )..startLiveDebugSession(
          sessionId: 'live',
          expiresAt: now.add(const Duration(minutes: 5)),
        );
    for (final wait in [Duration.zero, Duration.zero, _window]) {
      now = now.add(wait);
      await reporter.captureException(StateError('a'), stack);
    }
    expect(
      [for (final event in transport.events) event['diagnostics']],
      [
        {
          'sync': {'pending': 1},
        },
        null,
        {
          'sync': {'pending': 2},
        },
      ],
    );
  });

  test('an error a live debug session sent is no repeat once it is '
      'over', () async {
    final reporter =
        client(
          groups: () => {
            'sync': {'pending': 1},
          },
        )..startLiveDebugSession(
          sessionId: 'live',
          expiresAt: now.add(const Duration(minutes: 5)),
        );
    await reporter.captureException(StateError('a'), stack);
    reporter.stopLiveDebugSession();
    final result = await reporter.captureException(StateError('a'), stack);
    expect(result.outcome, CaptureOutcome.sent);
    expect(transport.events.last['diagnostics'], isNotNull);
  });

  group('an event over 64 KiB', () {
    /// About [bytes] of `extra`: at most 20 lists of 20 texts.
    Map<String, Object?> extraOf(int bytes) {
      final perList = bytes ~/ 20;
      return {
        for (var list = 0; list < 20; list++)
          'k$list': [
            for (var i = 0; i < 20; i++) 'word ' * (perList ~/ 20 ~/ 5),
          ],
      };
    }

    final groups = {
      'sync': {for (var i = 0; i < 32; i++) 'k$i': 'v' * 60},
      'queue': {for (var i = 0; i < 20; i++) 'k$i': 'v' * 60},
    };

    Future<Map<String, Object?>> sent(
      Map<String, Object?> extra, {
      bool crashDiagnostics = true,
      StackTrace? trace,
    }) async {
      final reporter = client(
        groups: () => groups,
        crashDiagnostics: crashDiagnostics,
      )..addBreadcrumb('List opened');
      final result = await reporter.captureException(
        StateError('a'),
        trace ?? stack,
        extra: extra,
        tags: {AllowedTag.feature: 'lists'},
      );
      expect(result.outcome, CaptureOutcome.sent);
      final event = transport.events.last;
      expect(event['eventId'], result.eventId);
      expect(_messages(event), ['List opened']);
      expect(event['tags'], {'feature': 'lists'});
      return event;
    }

    test('goes without its diagnostics when that is enough, and says '
        'so', () async {
      final small = await sent(extraOf(40000));
      expect(small['diagnostics'], groups);
      expect(small, contains('extra'));

      final large = await sent(extraOf(62000));
      expect(large, contains('extra'));
      expect(large['diagnostics'], {
        'noticebird': {
          'diagnostics_dropped': 'too_large',
          'dropped_values': 52,
        },
      });
    });

    test('goes without its extra when that alone is too large, and keeps its '
        'diagnostics', () async {
      final event = await sent(extraOf(90000));
      expect(event, isNot(contains('extra')));
      expect(event['diagnostics'], {
        ...groups,
        'noticebird': {'extra_dropped': 'too_large'},
      });
    });

    test('says so without crashDiagnostics too', () async {
      final event = await sent(extraOf(90000), crashDiagnostics: false);
      expect(event, isNot(contains('extra')));
      expect(event['diagnostics'], {
        'noticebird': {'extra_dropped': 'too_large'},
      });
    });

    test('goes without both when neither is enough', () async {
      final event = await sent(
        extraOf(5000),
        // Three bytes a character.
        trace: StackTrace.fromString(
          [
            for (var i = 0; i < 40; i++)
              '#$i ${'\u4e2d' * 505} (package:app/a.dart:1:1)',
          ].join('\n'),
        ),
      );
      expect(event, isNot(contains('extra')));
      expect(event['diagnostics'], {
        'noticebird': {
          'extra_dropped': 'too_large',
          'diagnostics_dropped': 'too_large',
          'dropped_values': 52,
        },
      });
    });

    test('has nothing to say under regulatedStrict, where it has no '
        'extra', () async {
      await client(
        groups: () => groups,
        profile: CrashPrivacyProfile.regulatedStrict,
      ).captureException(StateError('a'), stack, extra: extraOf(90000));
      expect(transport.events.single, isNot(contains('extra')));
      expect(transport.events.single, isNot(contains('diagnostics')));
    });

    test('is noted in a debug build once, and not for a repeat', () async {
      final notes = <String>[];
      await runZoned(
        () async {
          final reporter = client(groups: () => groups);
          for (var i = 0; i < 2; i++) {
            await reporter.captureException(
              StateError('a'),
              stack,
              extra: extraOf(90000),
            );
          }
        },
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, line) => notes.add(line),
        ),
      );
      expect(transport.events, hasLength(1));
      expect(notes, ['noticebird: event too large, sent without its extra']);
    });
  });
}

/// The default [NoticebirdConfig.deduplicationWindow].
const _window = Duration(minutes: 1);

List<Object?> _messages(Map<String, Object?> event) => [
  for (final step in event['breadcrumbs'] as List? ?? const [])
    (step as Map)['message'],
];

final class _BrokenDate implements DateTime {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('no date');
}

final class _Unreadable implements Map<String, Object?> {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('unreadable');
}
