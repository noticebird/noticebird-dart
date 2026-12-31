import 'package:bloc/bloc.dart';
import 'package:noticebird/noticebird.dart';

/// Records the state changes of every bloc and cubit as breadcrumbs, so a
/// crash report shows them:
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
/// `state`. A step holds type names, as [BreadcrumbNames.typeName] writes
/// them and cut to [TypedBreadcrumb.maxDetailStringLength], and what
/// [details] answers; never an object's text or a value of its own accord.
///
/// It reports no errors: [onError] only reaches [observer]. The app reports
/// a bloc's error itself, once.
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
  /// same name.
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
  /// of that either, the step reads `A bloc changed` and has no action.
  final String? Function(BlocBase<dynamic> bloc)? nameOf;

  /// Whether a bloc is left out of the trail, such as the one of the app's
  /// feedback form. When it throws, the bloc is left out. [observer] still
  /// gets its callbacks.
  final bool Function(BlocBase<dynamic> bloc)? skip;

  /// The app's own observer, which gets every callback as [Bloc.observer]
  /// would, before a step is recorded; what it throws reaches the bloc, as
  /// it does without this one.
  final BlocObserver? observer;

  @override
  void onCreate(BlocBase<dynamic> bloc) {
    super.onCreate(bloc);
    observer?.onCreate(bloc);
  }

  @override
  void onEvent(Bloc<dynamic, dynamic> bloc, Object? event) {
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
