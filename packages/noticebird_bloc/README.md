# noticebird_bloc

The state changes and the failures of an app's blocs and cubits as
[Noticebird](https://noticebird.com) breadcrumbs, so a crash report shows
what the app's state did before the crash, and which bloc failed.

It is pure Dart and builds on [`noticebird`](../noticebird) and `bloc` 9.1 or
later; an app that uses `flutter_bloc` has the latter already. The packages
are not on pub.dev: depend on it from the repository at the release's tag, as
[Depend on the SDK](../../docs/integration.md#1-depend-on-the-sdk) shows.

```dart
import 'package:noticebird_bloc/noticebird_bloc.dart';

Bloc.observer = NoticebirdBlocObserver();
```

Set it after Noticebird's start and before the first bloc is made: a bloc
keeps the observer it found when it was made.

## A step

Every change is one step in category `bloc`, whether a cubit or a bloc makes
it:

| Field | Value |
|---|---|
| message | `CartBloc changed` |
| action | `bloc.CartBloc`, the same for every change of that type |
| details | `event`, the type of the event (a bloc's only), and `state`, the type of the new state |

A step holds the names of types, written as `BreadcrumbNames.typeName` writes
them and cut to 64 characters, and never the text of an event or a state.
Under `regulatedStrict` an event carries no detail that is a string, so
`event` and `state` are left out there and the step still names the bloc.

## A failure

Every error a bloc or a cubit reports is one step too, at level error:

| Field | Value |
|---|---|
| message | `CartBloc failed` |
| details | `error`, the type of the error; `state`, the type of the state the bloc is in; `lastEvent`, the type of the last event it received (a bloc's only) |

It has no action. A bloc that reports one failure twice while it handles an event,
from `emit` and then from the event's handler, leaves one step: the same error with
the same stack trace, until an event of the bloc is done. After that it is a new
step. Every error a cubit reports is one, so an `emit` after its `close` whose error
the cubit catches and passes to `addError` leaves two.

- `lastEvent` is the last event the bloc received, not proven to be the cause: a
  bloc can handle several at once.
- `addError`, an `emit` that throws and an event handler that throws reach an
  observer. A cubit's method that throws by itself does not, and leaves no step:
  catch the error there and pass it to `addError`.
- The step is there before `observer` gets the error, so a report the app makes in
  its own observer holds it. A bloc that overrides `onError` and reports before it
  calls `super.onError` comes first, and its report does not hold the step.

## What the app decides

```dart
Bloc.observer = NoticebirdBlocObserver(
  // More about a change: the event is null for a cubit.
  details: (bloc, event, state) => {
    if (state is ListState) ...{
      'status': state.status.name,
      'items': state.items.length,
    },
  },
  // Not in the trail: the feedback form's own typing.
  skip: (bloc) => bloc is FeedbackFormCubit,
  // The observer the app already has gets every callback.
  observer: AppBlocObserver(),
);
```

- `details` follows the rules of every breadcrumb's details: numbers, booleans
  and short identifier-like strings, at most 16 with `event` and `state` among
  them. It is asked for a change, not for a failure. Give what you chose to
  show, a status or a count, never what a user typed. A detail named `event` or
  `state` replaces the type.
- A `details` that throws costs only its own details, a `skip` that throws
  leaves the bloc out, and a `nameOf` (below) that throws leaves the name to
  the type: none of them reaches the app.
- `observer` gets its callbacks as `Bloc.observer` would, those of a bloc
  that is left out too: before the step of a change is recorded, and after that
  of a failure. What it throws reaches the bloc, as it does without this package.

A bloc that changes with every keystroke pushes the steps before it out of an
event's 50 breadcrumbs: leave it out.

## Obfuscated builds

A build with `--obfuscate`, and a release build for the web, minifies the
names of types. Without help a step then reads `fl changed`, with the action
`bloc.fl`, the event `dl` and the state `el` (on the web `minified_b6` and
the like), and another build may give the same type another name. Name what
you want to read yourself:

```dart
Bloc.observer = NoticebirdBlocObserver(
  nameOf: (bloc) => switch (bloc) {
    CartBloc() => 'CartBloc',
    _ => null, // the type's own name
  },
  details: (bloc, event, state) => {
    if (state is CartState) 'state': state.status.name,
  },
);
```

An enum value's `name` is not minified. `nameOf` names a type, so it answers
the same for each of its blocs, never an id. Its answer is written as a
type's name is (`Cart bloc` as `Cart_bloc`); an answer without a letter
(a–z) or a digit counts as none. When the type's own name is not usable
either, the step reads `A bloc changed` and has no action, or `A bloc failed`.

## Errors

The observer reports no errors: it records the step of a failure and passes
`onError` on to `observer`. Report an error where the app handles it, once, with
`Noticebird.captureException(error, stack, handled: true)`.

## Testing

The steps go to the client attached to `Noticebird`, so a test attaches a
`NoticebirdRecorder` and reads its trail:

```dart
import 'package:noticebird/testing.dart';

final recorder = NoticebirdRecorder()..attach();
addTearDown(recorder.close);
Bloc.observer = NoticebirdBlocObserver();

CartCubit().addItem();
expect(recorder.client.recentBreadcrumbs.single.action, 'bloc.CartCubit');
```
