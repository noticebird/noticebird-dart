import 'package:bloc/bloc.dart';
import 'package:noticebird/noticebird.dart';

/// Records the state changes and the failures of every bloc and cubit as
/// breadcrumbs, so a crash report shows what led to it and which bloc failed:
///
/// ```dart
/// Bloc.observer = NoticebirdBlocObserver();
/// ```
///
/// Set it before the first bloc is made: a bloc keeps the observer it found
/// then. The steps go to the client attached to `Noticebird`; before one is
/// attached they go nowhere.
///
/// Every change is one step, a [Bloc]'s transition and a [Cubit]'s change
/// alike, in category `bloc`: the message `CartBloc changed`, the action
/// `bloc.CartBloc`, the same for every change of that type, and as its
/// details the types of the `event` (a [Bloc]'s only) and of the new
/// `state`.
///
/// Every error a bloc reports is one step too, at level error: the message
/// `CartBloc failed`, and as its details the types of the `error`, of the
/// `state` the bloc is in and of the `lastEvent` it received (a [Bloc]'s
/// only). That event is the last one, not proven to be the cause: a bloc can
/// handle several at once. The step is there before [observer] gets the
/// error, so a report the app makes there holds it.
///
/// - `addError`, an `emit` that throws and an event handler that throws reach
///   an observer. A cubit's method that throws by itself does not: it leaves
///   no step, unless the cubit passes the error to `addError`.
/// - A bloc that overrides `onError` and reports before it calls
///   `super.onError` comes first: that report does not hold the step.
/// - One failure reported twice is one step: an error that `emit` reports and
///   the event handler after it, with the same stack trace. An error that comes
///   back is a new step, also when it is the same `const` or enum value.
///
/// A step holds type names, as [BreadcrumbNames.typeName] writes them and cut
/// to [TypedBreadcrumb.maxDetailStringLength], and of a change what [details]
/// answers; never an object's text or a value of its own accord.
///
/// It reports no errors: the app reports a bloc's error itself, once.
final class NoticebirdBlocObserver extends BlocObserver {
  const NoticebirdBlocObserver({
    this.details,
    this.nameOf,
    this.skip,
    this.observer,
  });

  /// The app's own details of a change: of [Bloc] or [Cubit] `bloc`, the
  /// `event` that led to it (`null` for a cubit) and the new `state`. They
  /// come after `event` and `state`, and replace those when they have the
  /// same name. Not asked for a failure.
  ///
  /// What it answers leaves the device by the rules of every breadcrumb's
  /// details ([TypedBreadcrumb.details]): a status, a count, never what a
  /// user typed. When it throws, the step goes without them.
  final Map<String, Object> Function(
    BlocBase<dynamic> bloc,
    Object? event,
    Object? state,
  )?
  details;

  /// The app's name for the type of a bloc, or `null` for the type's own:
  /// needed in a build whose type names are minified (`--obfuscate`, a
  /// release build for the web), where a type's own name says nothing.
  ///
  /// It names a type, the same for each of its blocs, and is written as a
  /// type's name is (`Cart bloc` as `Cart_bloc`). When nothing of it is
  /// left, or it throws, the type's own name is used; when nothing is left
  /// of that either, the step reads `A bloc changed` and has no action, or
  /// `A bloc failed`.
  final String? Function(BlocBase<dynamic> bloc)? nameOf;

  /// Whether a bloc is left out of the trail, such as the one of the app's
  /// feedback form. When it throws, the bloc is left out. [observer] still
  /// gets its callbacks.
  final bool Function(BlocBase<dynamic> bloc)? skip;

  /// The app's own observer, which gets every callback as [Bloc.observer]
  /// would: before the step of a change is recorded, and after that of a
  /// failure. What it throws reaches the bloc, as it does without this one.
  final BlocObserver? observer;

  @override
  void onCreate(BlocBase<dynamic> bloc) {
    super.onCreate(bloc);
    observer?.onCreate(bloc);
  }

  @override
  void onEvent(Bloc<dynamic, dynamic> bloc, Object? event) {
    _factsOf(bloc).lastEvent = event?.runtimeType;
    super.onEvent(bloc, event);
    observer?.onEvent(bloc, event);
  }

  @override
  void onTransition(
    Bloc<dynamic, dynamic> bloc,
    Transition<dynamic, dynamic> transition,
  ) {
    super.onTransition(bloc, transition);
    observer?.onTransition(bloc, transition);
    _record(bloc, transition.event, transition.nextState);
  }

  @override
  void onChange(BlocBase<dynamic> bloc, Change<dynamic> change) {
    super.onChange(bloc, change);
    observer?.onChange(bloc, change);
    // A Bloc's change follows its transition, which is recorded.
    if (bloc is! Bloc) _record(bloc, null, change.nextState);
  }

  @override
  void onError(BlocBase<dynamic> bloc, Object error, StackTrace stackTrace) {
    _recordFailure(bloc, error, stackTrace);
    super.onError(bloc, error, stackTrace);
    observer?.onError(bloc, error, stackTrace);
  }

  @override
  void onDone(
    Bloc<dynamic, dynamic> bloc,
    Object? event, [
    Object? error,
    StackTrace? stackTrace,
  ]) {
    super.onDone(bloc, event, error, stackTrace);
    observer?.onDone(bloc, event, error, stackTrace);
  }

  @override
  void onClose(BlocBase<dynamic> bloc) {
    super.onClose(bloc);
    observer?.onClose(bloc);
  }

  void _record(BlocBase<dynamic> bloc, Object? event, Object? state) {
    try {
      if (skip?.call(bloc) ?? false) return;
      final name = _blocName(bloc);
      Noticebird.addBreadcrumb(
        '${name ?? 'A bloc'} changed',
        action: name == null ? null : 'bloc.$name',
        category: 'bloc',
        details: {
          if (event != null) 'event': ?_typeName(event),
          'state': ?_typeName(state),
          ..._ownDetails(bloc, event, state),
        },
      );
    } catch (_) {
      // Reporting must never affect the host application.
    }
  }

  void _recordFailure(
    BlocBase<dynamic> bloc,
    Object error,
    StackTrace stackTrace,
  ) {
    try {
      final facts = _factsOf(bloc);
      if (facts.isRepeat(error, stackTrace)) return;
      if (skip?.call(bloc) ?? false) return;
      Noticebird.addBreadcrumb(
        '${_blocName(bloc) ?? 'A bloc'} failed',
        category: 'bloc',
        level: BreadcrumbLevel.error,
        details: {
          'error': ?_typeName(error),
          'state': ?_typeName(bloc.state),
          if (facts.lastEvent case final event?) 'lastEvent': ?_name('$event'),
        },
      );
    } catch (_) {
      // Reporting must never affect the host application.
    }
  }

  String? _blocName(BlocBase<dynamic> bloc) {
    try {
      if (nameOf?.call(bloc) case final given?) {
        if (_name(given) case final name?) return name;
      }
    } catch (_) {
      // A nameOf that fails leaves the name to the type.
    }
    return _typeName(bloc);
  }

  Map<String, Object> _ownDetails(
    BlocBase<dynamic> bloc,
    Object? event,
    Object? state,
  ) {
    try {
      // Copied here, so a lazy map that throws costs only its own entries.
      return {...?details?.call(bloc, event, state)};
    } catch (_) {
      return const {};
    }
  }

  static String? _typeName(Object? value) => _name('${value.runtimeType}');

  /// [typeName] as a step writes it, or `null` when nothing of it is left.
  /// Cut to what a detail holds, it fits an action too.
  static String? _name(String typeName) {
    final name = BreadcrumbNames.typeName(typeName);
    if (name.isEmpty) return null;
    return name.length <= TypedBreadcrumb.maxDetailStringLength
        ? name
        : name.substring(0, TypedBreadcrumb.maxDetailStringLength);
  }
}

/// What a failure's step needs of what came before it, by bloc: outside the
/// observer, so that stays const, and gone with the bloc.
final _facts = Expando<_BlocFacts>('noticebird_bloc');

_BlocFacts _factsOf(BlocBase<dynamic> bloc) => _facts[bloc] ??= _BlocFacts();

/// Types and identities, never the event or the error itself: those can hold
/// what a user typed, and would be kept alive.
final class _BlocFacts {
  /// The type of the last event the bloc received.
  Type? lastEvent;

  /// The identity of each error the bloc reported, by its stack trace.
  final _reported = Expando<int>();

  /// Whether the bloc reported [error] with [stackTrace] before: the very same
  /// objects, as a `rethrow` passes them on. The trace tells a failure from the
  /// next one with the same `const` error; [StackTrace.empty], one object for
  /// all, tells nothing.
  bool isRepeat(Object error, StackTrace stackTrace) {
    if (identical(stackTrace, StackTrace.empty)) return false;
    final id = identityHashCode(error);
    if (_reported[stackTrace] == id) return true;
    _reported[stackTrace] = id;
    return false;
  }
}
