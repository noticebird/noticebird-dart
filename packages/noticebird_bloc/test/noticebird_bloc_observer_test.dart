// NoticebirdBlocObserver: the steps that real blocs and cubits leave in the
// event a real client builds.

import 'dart:async';
import 'dart:collection';

import 'package:bloc/bloc.dart';
import 'package:noticebird/noticebird.dart';
import 'package:noticebird/testing.dart';
import 'package:noticebird_bloc/noticebird_bloc.dart';
import 'package:test/test.dart';

const _email = 'jane@example.com';

void main() {
  late NoticebirdRecorder recorder;
  final defaultObserver = Bloc.observer;

  setUp(() => recorder = NoticebirdRecorder()..attach());
  tearDown(() {
    recorder.close();
    Bloc.observer = defaultObserver;
  });

  /// The steps, without their times, of an event captured now: the first
  /// one, so the observer captured none, and one that left nothing out.
  Future<List<Map<String, Object?>>> trail() async {
    expect(recorder.events, isEmpty);
    await recorder.client.captureException(
      StateError('end'),
      StackTrace.current,
    );
    final event = recorder.events.single;
    expect(event['breadcrumbDrops'], isNull);
    return [
      for (final step in event['breadcrumbs'] as List<Object?>? ?? const [])
        {...step! as Map<String, Object?>}..remove('at'),
    ];
  }

  group('a change', () {
    test('of a cubit is one step with its new state', () async {
      Bloc.observer = const NoticebirdBlocObserver();
      SessionCubit()
        ..signIn(_email)
        ..signOut();

      expect(await trail(), [
        {
          'message': 'SessionCubit changed',
          'action': 'bloc.SessionCubit',
          'category': 'bloc',
          'details': {'state': 'SignedIn'},
        },
        {
          'message': 'SessionCubit changed',
          'action': 'bloc.SessionCubit',
          'category': 'bloc',
          'details': {'state': 'SignedOut'},
        },
      ]);
    });

    test('of a bloc is one step with its event and its new state', () async {
      Bloc.observer = const NoticebirdBlocObserver();
      await (SessionBloc()..add(const SignIn(_email))).close();

      expect(await trail(), [
        {
          'message': 'SessionBloc changed',
          'action': 'bloc.SessionBloc',
          'category': 'bloc',
          'details': {'event': 'SignIn', 'state': 'SignedIn'},
        },
      ]);
    });

    test('never carries the text of an event or a state', () async {
      Bloc.observer = const NoticebirdBlocObserver();
      expect('${const SignedIn(_email)}', contains(_email));
      expect('${const SignIn(_email)}', contains(_email));
      SessionCubit().signIn(_email);
      await (SessionBloc()..add(const SignIn(_email))).close();

      // As the client recorded them, before it redacts anything.
      final recorded = recorder.client.recentBreadcrumbs;
      expect(recorded, hasLength(2));
      for (final step in recorded) {
        expect('${step.toJson()}', isNot(contains('jane')));
      }
    });

    test('keeps names that end in a credential word', () async {
      Bloc.observer = const NoticebirdBlocObserver();
      await (RefreshToken()..add(const ResetPassword())).close();

      expect(await trail(), [
        {
          'message': 'RefreshToken_ changed',
          'action': 'bloc.RefreshToken_',
          'category': 'bloc',
          'details': {'event': 'ResetPassword_', 'state': 'AwaitingPassword_'},
        },
      ]);
    });

    test('of types with long names keeps the start of each', () async {
      Bloc.observer = const NoticebirdBlocObserver();
      OrganizationSubscriptionInvitationOverviewSelectionAndFilteringCubit()
          .select();

      final step = (await trail()).single;
      expect(
        step['action'],
        'bloc.OrganizationSubscriptionInvitationOverviewSelectionAndFilteringC',
      );
      expect(step['details'], {
        'state':
            'OrganizationSubscriptionInvitationOverviewSelectionAndFilteringS',
      });
    });

    test('goes nowhere without a client', () {
      Bloc.observer = const NoticebirdBlocObserver();
      Noticebird.detach();
      final cubit = SessionCubit()..signIn(_email);
      expect(cubit.state, isA<SignedIn>());
      expect(recorder.client.recentBreadcrumbs, isEmpty);
    });
  });

  group('details', () {
    test('get the bloc, the event and the new state, and follow the '
        'types', () async {
      final given = <(Object?, Object?, Object?)>[];
      Bloc.observer = NoticebirdBlocObserver(
        details: (bloc, event, state) {
          given.add((bloc, event, state));
          return {'signedIn': state is SignedIn, 'attempts': 2};
        },
      );
      final cubit = SessionCubit()..signOut();
      const signIn = SignIn(_email);
      final bloc = SessionBloc()..add(signIn);
      await bloc.close();

      expect(given, [(cubit, null, cubit.state), (bloc, signIn, bloc.state)]);
      expect(
        [for (final step in await trail()) step['details']],
        [
          {'state': 'SignedOut', 'signedIn': false, 'attempts': 2},
          {
            'event': 'SignIn',
            'state': 'SignedIn',
            'signedIn': true,
            'attempts': 2,
          },
        ],
      );
    });

    test('replace a type under the same name', () async {
      Bloc.observer = NoticebirdBlocObserver(
        details: (_, _, state) => {
          'state': state is SignedIn ? 'signed_in' : 'signed_out',
        },
      );
      SessionCubit().signIn(_email);
      expect((await trail()).single['details'], {'state': 'signed_in'});
    });

    final failing = <String, NoticebirdBlocObserver>{
      'the function throws': NoticebirdBlocObserver(
        details: (_, _, _) => throw StateError('no details'),
      ),
      'the map throws as it is read': NoticebirdBlocObserver(
        details: (_, _, _) => _UnreadableMap(),
      ),
    };
    for (final MapEntry(key: what, value: observer) in failing.entries) {
      test('cost only themselves when $what', () async {
        Bloc.observer = observer;
        final cubit = SessionCubit()..signIn(_email);
        expect(cubit.state, isA<SignedIn>());
        expect(await trail(), [
          {
            'message': 'SessionCubit changed',
            'action': 'bloc.SessionCubit',
            'category': 'bloc',
            'details': {'state': 'SignedIn'},
          },
        ]);
      });
    }
  });

  group('a name', () {
    Future<Map<String, Object?>> stepOf(
      Cubit<int> Function() cubit,
      String? Function(BlocBase<dynamic> bloc)? nameOf,
    ) async {
      Bloc.observer = NoticebirdBlocObserver(nameOf: nameOf);
      cubit().emit(1);
      return (await trail()).single;
    }

    test('of the app takes the place of the type', () async {
      final step = await stepOf(
        CounterCubit.new,
        (bloc) => bloc is CounterCubit ? 'Cart total' : null,
      );
      expect(step['message'], 'Cart_total changed');
      expect(step['action'], 'bloc.Cart_total');
    });

    for (final (what, nameOf) in <(String, String? Function(Object))>[
      ('null', (_) => null),
      ('an empty name', (_) => ''),
      ('a name with nothing usable', (_) => ' ?'),
      ('an error', (_) => throw StateError('no name')),
    ]) {
      test('is the type\'s own when the app answers $what', () async {
        final step = await stepOf(CounterCubit.new, nameOf);
        expect(step['action'], 'bloc.CounterCubit');
      });
    }

    test('is absent for a type without a usable one', () async {
      expect(await stepOf(__.new, null), {
        'message': 'A bloc changed',
        'category': 'bloc',
        'details': {'state': 'int'},
      });
    });
  });

  group('a bloc left out', () {
    test('leaves no step, and the others do', () async {
      Bloc.observer = NoticebirdBlocObserver(
        skip: (bloc) => bloc is CounterCubit,
      );
      CounterCubit().emit(1);
      SessionCubit().signOut();
      expect(
        [for (final step in await trail()) step['action']],
        ['bloc.SessionCubit'],
      );
    });

    test('is one whose skip throws', () async {
      Bloc.observer = NoticebirdBlocObserver(
        skip: (_) => throw StateError('no answer'),
      );
      final cubit = SessionCubit()..signIn(_email);
      expect(cubit.state, isA<SignedIn>());
      expect(await trail(), isEmpty);
    });
  });

  group('the app\'s own observer', () {
    test('gets every callback as Bloc.observer would', () async {
      Future<List<Object?>> callbacksOf(
        BlocObserver Function(BlocObserver own) observer,
      ) async {
        final own = _CallbackObserver();
        Bloc.observer = observer(own);
        final bloc = CounterBloc()..add(1);
        await bloc.close();
        final cubit = CounterCubit()
          ..emit(1)
          ..fail('error');
        await cubit.close();
        return own.callbacks;
      }

      final alone = await callbacksOf((own) => own);
      expect(
        [for (final callback in alone) (callback! as List).first],
        [
          for (final name in ['onCreate', 'onEvent', 'onTransition'])
            '$name CounterBloc',
          for (final name in ['onChange', 'onDone', 'onClose'])
            '$name CounterBloc',
          for (final name in ['onCreate', 'onChange', 'onError', 'onClose'])
            '$name CounterCubit',
        ],
      );
      expect(
        await callbacksOf(
          (own) => NoticebirdBlocObserver(skip: (_) => true, observer: own),
        ),
        alone,
      );
      expect(
        await callbacksOf((own) => NoticebirdBlocObserver(observer: own)),
        alone,
      );
    });

    test('that throws reaches the bloc, whose change then leaves only its '
        'failure', () async {
      Bloc.observer = NoticebirdBlocObserver(observer: _RefusingObserver());
      final cubit = SessionCubit();
      expect(() => cubit.signIn(_email), throwsStateError);
      expect(cubit.state, const SignedOut());
      expect(
        [for (final step in await trail()) step['message']],
        ['SessionCubit failed'],
      );
    });
  });

  group('a failure', () {
    /// The step of a failure of [bloc] as the trail writes it.
    Map<String, Object?> failed(
      String bloc, {
      String error = 'StateError',
      String? state,
      String? lastEvent,
    }) => {
      'message': '$bloc failed',
      'category': 'bloc',
      'level': 'error',
      'details': {'error': error, 'state': ?state, 'lastEvent': ?lastEvent},
    };

    /// The messages of the failures in the trail.
    Future<List<Object?>> failures() async => [
      for (final step in await trail())
        if (step['level'] == 'error') step['message'],
    ];

    test('of a cubit is one step with its error and its state', () async {
      Bloc.observer = const NoticebirdBlocObserver();
      CounterCubit().fail(StateError(_email));
      expect(await trail(), [failed('CounterCubit', state: 'int')]);
    });

    test('of a bloc names the last event it got too', () async {
      Bloc.observer = const NoticebirdBlocObserver();
      await (FailingBloc()..add(const SignIn(_email))).close();
      expect(await trail(), [
        failed('FailingBloc', state: 'SignedOut', lastEvent: 'SignIn'),
      ]);
    });

    test('never carries the text of an error, an event or a state', () async {
      Bloc.observer = const NoticebirdBlocObserver();
      await (FailingBloc()..add(const SignIn(_email))).close();
      // As the client recorded it, before it redacts anything.
      final step = recorder.client.recentBreadcrumbs.single;
      expect('${step.toJson()}', isNot(contains('jane')));
    });

    test('is in the event the app\'s own observer captures', () async {
      final reports = <Future<Object?>>[];
      Bloc.observer = NoticebirdBlocObserver(
        observer: _ReportingObserver(
          (error, stackTrace) =>
              reports.add(recorder.client.captureException(error, stackTrace)),
        ),
      );
      await (FailingBloc()..add(const SignIn(_email))).close();
      await Future.wait(reports);

      final steps = recorder.events.single['breadcrumbs']! as List<Object?>;
      expect(steps.single, containsPair('message', 'FailingBloc failed'));
    });

    test('is not captured, and reaches the app\'s own observer', () async {
      final own = _CallbackObserver();
      Bloc.observer = NoticebirdBlocObserver(observer: own);
      CounterCubit().fail(StateError('failed'));
      expect(own.callbacks, hasLength(2));
      // The trail's own capture is the only one.
      expect(await failures(), ['CounterCubit failed']);
    });

    test('that emit and the handler both report is one step', () async {
      final own = _CallbackObserver();
      Bloc.observer = NoticebirdBlocObserver(observer: own);
      final uncaught = <Object>[];
      await runZonedGuarded(
        () => (RefusedBloc()..add(1)).close(),
        (error, _) => uncaught.add(error),
      );
      expect(uncaught, hasLength(1));
      expect(
        own.callbacks.where((c) => '${(c! as List).first}'.contains('onError')),
        hasLength(2),
      );
      expect(await failures(), ['RefusedBloc failed']);
    });

    test(
      'that a handler catches from emit and passes on is one step',
      () async {
        Bloc.observer = const NoticebirdBlocObserver();
        await (RefusedBloc(passesOn: true)..add(1)).close();
        expect(await failures(), ['RefusedBloc failed']);
      },
    );

    test('that comes back as the same error is a new step', () async {
      Bloc.observer = const NoticebirdBlocObserver();
      CounterCubit()
        ..fail(const _NetworkError())
        ..fail(const _NetworkError());
      await runZonedGuarded(() async {
        // Two at once: they fail beside each other.
        final bloc = RethrowingBloc(const _NetworkError())
          ..add(1)
          ..add(2);
        await pumpEventQueue();
        bloc.add(3);
        await bloc.close();
      }, (_, _) {});
      expect(await failures(), [
        for (var i = 0; i < 2; i++) 'CounterCubit failed',
        for (var i = 0; i < 3; i++) 'RethrowingBloc failed',
      ]);
    });

    for (final passesOn in [false, true]) {
      test('of a cached future is a step for each event that awaits it and '
          '${passesOn ? 'passes it on' : 'lets it go'}', () async {
        Bloc.observer = const NoticebirdBlocObserver();
        await runZonedGuarded(() async {
          final cached = Future<int>.error(
            const _NetworkError(),
            StackTrace.current,
          )..ignore();
          final bloc = AwaitingBloc(cached, passesOn: passesOn)
            ..add(1)
            ..add(2);
          await pumpEventQueue();
          bloc.add(3);
          await bloc.close();
        }, (_, _) {});
        expect(await failures(), [
          for (var i = 0; i < 3; i++) 'AwaitingBloc failed',
        ]);
      });
    }

    test(
      'of a handler that goes on after its bloc closed is one step',
      () async {
        Bloc.observer = const NoticebirdBlocObserver();
        final uncaught = <Object>[];
        await runZonedGuarded(() async {
          final gate = Completer<void>();
          final bloc = LateBloc(gate.future)..add(1);
          await pumpEventQueue();
          final closed = bloc.close();
          gate.complete();
          await closed;
          await pumpEventQueue();
        }, (error, _) => uncaught.add(error));
        expect(uncaught, [isStateError]);
        expect(await failures(), ['LateBloc failed']);
      },
    );

    test('of a cubit is a step each time it is reported', () async {
      Bloc.observer = const NoticebirdBlocObserver();
      final trace = StackTrace.current;
      CounterCubit()
        ..fail(const _NetworkError(), trace)
        ..fail(const _NetworkError(), trace);
      expect(await failures(), ['CounterCubit failed', 'CounterCubit failed']);
    });

    test('that comes back without a trace is a new step', () async {
      Bloc.observer = const NoticebirdBlocObserver();
      // ignore: invalid_use_of_protected_member
      final add = CounterBloc().addError;
      add(const _NetworkError(), StackTrace.empty);
      add(const _NetworkError(), StackTrace.empty);
      expect(await failures(), ['CounterBloc failed', 'CounterBloc failed']);
    });

    test('of two blocs with the same error is one step each', () async {
      Bloc.observer = const NoticebirdBlocObserver();
      final error = StateError('shared');
      CounterCubit().fail(error);
      CounterCubit().fail(error);
      expect(await failures(), ['CounterCubit failed', 'CounterCubit failed']);
    });

    test('is named by nameOf, and does not ask details', () async {
      Bloc.observer = NoticebirdBlocObserver(
        nameOf: (_) => 'Cart',
        details: (_, _, _) => fail('details are of a change'),
      );
      CounterCubit().fail(StateError('failed'));
      expect(await trail(), [failed('Cart', state: 'int')]);
    });

    test('without a usable name is of a bloc', () async {
      Bloc.observer = const NoticebirdBlocObserver();
      // ignore: invalid_use_of_protected_member
      __().addError(StateError('failed'), StackTrace.empty);
      expect(await trail(), [failed('A bloc', state: 'int')]);
    });

    test('of a bloc left out leaves no step', () async {
      Bloc.observer = NoticebirdBlocObserver(skip: (_) => true);
      CounterCubit().fail(StateError('failed'));
      expect(await trail(), isEmpty);
    });
  });
}

/// Its text holds an e-mail address when signed in.
sealed class SessionState {
  const SessionState();
}

final class SignedOut extends SessionState {
  const SignedOut();
}

final class SignedIn extends SessionState {
  const SignedIn(this.email);
  final String email;

  @override
  String toString() => 'SignedIn($email)';
}

final class SignIn {
  const SignIn(this.email);
  final String email;

  @override
  String toString() => 'SignIn($email)';
}

final class SessionCubit extends Cubit<SessionState> {
  SessionCubit() : super(const SignedOut());

  void signIn(String email) => emit(SignedIn(email));
  void signOut() => emit(const SignedOut());
}

final class SessionBloc extends Bloc<SignIn, SessionState> {
  SessionBloc() : super(const SignedOut()) {
    on<SignIn>((event, emit) => emit(SignedIn(event.email)));
  }
}

final class ResetPassword {
  const ResetPassword();
}

final class AwaitingPassword {
  const AwaitingPassword();
}

final class RefreshToken extends Bloc<ResetPassword, AwaitingPassword?> {
  RefreshToken() : super(null) {
    on<ResetPassword>((event, emit) => emit(const AwaitingPassword()));
  }
}

final class CounterCubit extends Cubit<int> {
  CounterCubit() : super(0);

  void fail(Object error, [StackTrace stackTrace = StackTrace.empty]) =>
      addError(error, stackTrace);
}

final class CounterBloc extends Bloc<int, int> {
  CounterBloc() : super(0) {
    on<int>((event, emit) => emit(state + event));
  }
}

final class FailingBloc extends Bloc<SignIn, SessionState> {
  FailingBloc() : super(const SignedOut()) {
    on<SignIn>((event, emit) => addError(StateError(event.email)));
  }
}

/// Its state is refused, so `emit` reports the error, and the handler that
/// lets it through reports it again.
final class RefusedBloc extends Bloc<int, int> {
  RefusedBloc({bool passesOn = false}) : super(0) {
    on<int>((event, emit) async {
      try {
        emit(event);
      } catch (error, stackTrace) {
        if (!passesOn) rethrow;
        addError(error, stackTrace);
      }
    });
  }

  @override
  void onChange(Change<int> change) {
    super.onChange(change);
    throw StateError('refused');
  }
}

final class _NetworkError implements Exception {
  const _NetworkError();
}

/// Every event awaits the same future, and passes its failure on or lets it
/// go.
final class AwaitingBloc extends Bloc<int, int> {
  AwaitingBloc(Future<int> cached, {required bool passesOn}) : super(0) {
    on<int>((event, emit) async {
      try {
        await cached;
      } catch (error, stackTrace) {
        if (!passesOn) rethrow;
        addError(error, stackTrace);
      }
    });
  }
}

/// Adds an event once [gate] opens, whether it is closed or not.
final class LateBloc extends Bloc<int, int> {
  LateBloc(Future<void> gate) : super(0) {
    on<int>((event, emit) async {
      await gate;
      add(event + 1);
    });
  }
}

/// Every event fails with the same object, a moment after it came in.
final class RethrowingBloc extends Bloc<int, int> {
  RethrowingBloc(Object error) : super(0) {
    on<int>((event, emit) async {
      await Future<void>.value();
      throw error;
    });
  }
}

/// A type whose name leaves nothing.
// ignore: camel_case_types
final class __ extends Cubit<int> {
  __() : super(0);
}

final class OrganizationSubscriptionInvitationOverviewSelectionAndFilteringState {
  const OrganizationSubscriptionInvitationOverviewSelectionAndFilteringState();
}

final class OrganizationSubscriptionInvitationOverviewSelectionAndFilteringCubit
    extends
        Cubit<
          OrganizationSubscriptionInvitationOverviewSelectionAndFilteringState?
        > {
  OrganizationSubscriptionInvitationOverviewSelectionAndFilteringCubit()
    : super(null);

  void select() => emit(
    const OrganizationSubscriptionInvitationOverviewSelectionAndFilteringState(),
  );
}

final class _UnreadableMap extends MapBase<String, Object> {
  @override
  Iterable<String> get keys => throw StateError('unreadable');
  @override
  Object? operator [](Object? key) => throw StateError('unreadable');
  @override
  void operator []=(String key, Object value) {}
  @override
  void clear() {}
  @override
  Object? remove(Object? key) => null;
}

final class _RefusingObserver extends BlocObserver {
  @override
  void onChange(BlocBase<dynamic> bloc, Change<dynamic> change) {
    super.onChange(bloc, change);
    throw StateError('refused');
  }
}

/// An app's observer that reports every error itself.
final class _ReportingObserver extends BlocObserver {
  const _ReportingObserver(this.report);
  final void Function(Object error, StackTrace stackTrace) report;

  @override
  void onError(BlocBase<dynamic> bloc, Object error, StackTrace stackTrace) {
    super.onError(bloc, error, stackTrace);
    report(error, stackTrace);
  }
}

/// Every callback it gets: its name with the bloc's type, and its arguments.
final class _CallbackObserver extends BlocObserver {
  final List<Object?> callbacks = [];

  void _add(String name, BlocBase<dynamic> bloc, List<Object?> arguments) =>
      callbacks.add(['$name ${bloc.runtimeType}', ...arguments]);

  @override
  void onCreate(BlocBase<dynamic> bloc) {
    super.onCreate(bloc);
    _add('onCreate', bloc, const []);
  }

  @override
  void onEvent(Bloc<dynamic, dynamic> bloc, Object? event) {
    super.onEvent(bloc, event);
    _add('onEvent', bloc, [event]);
  }

  @override
  void onTransition(
    Bloc<dynamic, dynamic> bloc,
    Transition<dynamic, dynamic> transition,
  ) {
    super.onTransition(bloc, transition);
    _add('onTransition', bloc, [transition]);
  }

  @override
  void onChange(BlocBase<dynamic> bloc, Change<dynamic> change) {
    super.onChange(bloc, change);
    _add('onChange', bloc, [change]);
  }

  @override
  void onError(BlocBase<dynamic> bloc, Object error, StackTrace stackTrace) {
    super.onError(bloc, error, stackTrace);
    _add('onError', bloc, [error, stackTrace]);
  }

  @override
  void onDone(
    Bloc<dynamic, dynamic> bloc,
    Object? event, [
    Object? error,
    StackTrace? stackTrace,
  ]) {
    super.onDone(bloc, event, error, stackTrace);
    _add('onDone', bloc, [event, error, stackTrace]);
  }

  @override
  void onClose(BlocBase<dynamic> bloc) {
    super.onClose(bloc);
    _add('onClose', bloc, const []);
  }
}
