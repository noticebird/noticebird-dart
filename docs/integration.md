# Integrating Noticebird

This guide covers a full consumer integration of a Flutter app. For the
shortest possible wiring, see the `noticebird_flutter` README; for a runnable
app, see `packages/noticebird_flutter/example`.

## 1. Depend on the SDK

A Flutter app depends on `noticebird_flutter`; the client (`noticebird`) and
the protocol package come with it, and it re-exports both.

The packages are not on pub.dev: an app takes them from the repository, at the
release's tag. A git package's own dependencies are resolved from pub.dev, so
the app also names `noticebird` and `noticebird_protocol` at the same tag, as
`dependency_overrides`:

```yaml
dependencies:
  noticebird_flutter:
    git:
      url: https://github.com/noticebird/noticebird-dart.git
      ref: v0.11.0
      path: packages/noticebird_flutter
  noticebird_native: # only for native crashes, §11
    git:
      url: https://github.com/noticebird/noticebird-dart.git
      ref: v0.11.0
      path: packages/noticebird_native
  noticebird_bloc: # only for an app that uses bloc, §3
    git:
      url: https://github.com/noticebird/noticebird-dart.git
      ref: v0.11.0
      path: packages/noticebird_bloc

dependency_overrides:
  noticebird:
    git:
      url: https://github.com/noticebird/noticebird-dart.git
      ref: v0.11.0
      path: packages/noticebird
  noticebird_protocol:
    git:
      url: https://github.com/noticebird/noticebird-dart.git
      ref: v0.11.0
      path: packages/noticebird_protocol
```

Move every `ref` together: the six packages are released as one version.

Native crash capture is a separate add-on package, `noticebird_native`
(§11); a consumer that does not add it carries no native code. The
breadcrumbs of an app's blocs and cubits are one too, `noticebird_bloc` (§3),
the only package that depends on `bloc`. The symbols of a release are uploaded
with `noticebird_cli` (§11), which is no part of the app. A program outside
Flutter uses the pure-Dart client `noticebird` on its own (§12).

## 2. Start

Start Noticebird first, before auth, DI or any other service, so errors
during the rest of startup are already covered:

```dart
import 'package:noticebird_flutter/noticebird_flutter.dart';

Future<void> main() async {
  await NoticebirdFlutter.start(
    apiUrl: CrashHttpTransport.hostedApiUrl,
    publishableKey: const String.fromEnvironment('NOTICEBIRD_KEY'),
    appName: 'my_app',
  );
  runApp(const MyApp());
}

// The app's navigator: navigation breadcrumbs and the screen's route (§3).
MaterialApp(
  navigatorObservers: [NoticebirdNavigatorObserver(tracksRouteTemplate: true)],
);
```

The start:

- makes the client and attaches it to the `Noticebird` facade, so the app
  reports from anywhere (`Noticebird.captureException(…)`); every facade call
  is a no-op while no client is attached;
- names the app `appName`, with the version and build the platform reports,
  and fills each feedback report's locale with the platform's;
- installs the global error handlers (§3);
- keeps what does not get through in the app's support directory
  (`noticebird/crashes`, `noticebird/feedback`), and sends what waits at
  start, each time the app comes back to the foreground, and when the
  connection returns (§8);
- delivers the native crash reports of earlier runs with `nativeCrashes`
  (§11).

It never fails on the platform and never hangs: a plugin read that throws or
does not answer within `NoticebirdFlutter.platformReadTimeout` is done
without (the version is then `unknown`, there is no default store or no
connection trigger). It throws an `ArgumentError` only for an argument no
start can work with: an `appName` the protocol refuses, a `breadcrumbBuffer`
out of range, an unencrypted store under `regulatedStrict`. A second `start`,
also one made while the first is starting, answers the first.

`platformReadFailures` lists the reads the start went on without, each a
`PlatformReadFailure` with its `read` (`packageInfo` or `supportDirectory`),
`error` and `stackTrace` (a `TimeoutException` when it did not answer), for a
host that reports what its start did without:

```dart
final noticebird = await NoticebirdFlutter.start(…);
for (final failure in noticebird.platformReadFailures) {
  Noticebird.captureException(failure.error, failure.stackTrace,
      handled: true, tags: {AllowedTag.operation: 'start.${failure.read}'});
}
```

### The API and the key

- `apiUrl` is the API's base: `CrashHttpTransport.hostedApiUrl`
  (`https://api.noticebird.com`), or a local, staging, self-hosted or proxied
  one, a path prefix included (`https://example.com/noticebird`). The SDK
  adds its routes itself — `/v1/envelope` for crash events, the feedback
  routes for feedback — so the URL never names a route. A URL that is not
  `http` or `https` with a host, that has a query, a fragment or
  credentials, or that ends in `/v1`, `/v1/envelope` or `/v1/feedback` is
  refused. The SDK never picks an API by itself.
- `publishableKey` must be a publishable key, `<prefix>_pk_<token>`
  (Noticebird issues `noticebird_pk_…` keys); anything else, a secret
  `…_sk_…` key included, is refused.
- Without both an `apiUrl` and a `publishableKey` — either absent or empty,
  as from a missing `--dart-define`, or one that cannot work — the start
  makes a client that uploads nothing and sends no feedback; a debug build
  prints why. The key goes out as
  `Authorization: Bearer <key>`. The project, environment and privacy
  profile are derived server-side from the key and are never trusted from the
  event payload.
- `httpClient` sends over the host's own HTTP stack.
- `uploadCrashes: false` makes a build that uploads no crash events but still
  keeps the breadcrumb trail, the user and the route, and still sends
  feedback: a capture is then `discarded`.

### The start's options

| Option | Default | Notes |
|---|---|---|
| `privacyProfile` | `privacyDefault` | §9. |
| `pii` | all identity fields | §5. |
| `shouldCapture` | none (capture everything) | The capture filter every channel asks; §4. |
| `dependencyOf` | none | The service an error is the failure of, asked on every channel; §4. |
| `breadcrumbBuffer` | 100 | The breadcrumbs kept in memory (50–200): the trail of a feedback report. |
| `beforeBreadcrumb` | none | The app's own look at every breadcrumb: change it, or `null` to leave it out; §4. |
| `nativeCrashes` | none (off) | `NativeCrashCapture()` from `noticebird_native`; §11. |
| `nativeCrashDiagnostics` | `false` | Sends the groups of `feedbackContextDiagnostics` with a native crash too; §11. |
| `onFeedbackSettled`, `feedbackContextDiagnostics` | none | §6. |
| `crashStore`, `feedbackStore` | in the support directory | The host's own stores; §8. |
| `installErrorHandlers` | `true` | §3. |
| `background` | `false` | A headless engine's start; below. |

`start` answers a `NoticebirdFlutter`: its `client`, its
`platformReadFailures`, and `close()`, which puts back the handlers it
installed (each only while it is still the start's), stops
its triggers and detaches the client. The HTTP client of `httpClient` stays
the host's. A later `start` starts anew, with a client of its own on the same
stores: do not use the old `client` after `close()`.

### A background engine

A headless engine (a background task) starts with the same arguments and
`background: true`. Its client reports and records its run for native
crashes, but delivers nothing of earlier runs, flushes nothing by itself and
keeps no store, since two engines must not share one: an event it cannot send
is kept in memory only.

## 3. Error handlers, zones, state changes and navigation

The start installs `FlutterError.onError` (an error the framework caught,
tagged with its library) and `PlatformDispatcher.onError` (an error nothing
caught, fatal), each chained to the handler it replaces. Without a previous
`PlatformDispatcher` handler, the error is printed and handled, so it cannot
take down the app.

The start installs no zone: `PlatformDispatcher.onError` catches what nothing
else does. A host that runs its app in a guarded zone of its own starts
inside it and reports from its handler with `reportZoneError`:

```dart
runZonedGuarded(() async {
  await NoticebirdFlutter.start(apiUrl: api, publishableKey: key, appName: 'my_app');
  runApp(const MyApp());
}, NoticebirdFlutter.reportZoneError);
```

A host whose own handlers stay in place passes `installErrorHandlers: false`
and reports from them with `Noticebird.captureException`.

### State changes

The client and the start know no state-management library. For blocs and
cubits the add-on `noticebird_bloc` (§1) records every state change; for
another library, write a few lines in the observer it has.

#### bloc

```dart
import 'package:noticebird_bloc/noticebird_bloc.dart';

// Once, after the start and before the first bloc is made.
Bloc.observer = NoticebirdBlocObserver();
```

Every change of a bloc or a cubit is then one step: `CartBloc changed`, with
the action `bloc.CartBloc`, the category `bloc` and as its details the types
of the `event` (a bloc's only) and the new `state`. It never holds the text
of an event or a state. What the app adds, it chooses:

```dart
Bloc.observer = NoticebirdBlocObserver(
  // Details beside `event` and `state`; the event is null for a cubit.
  details: (bloc, event, state) => {
    if (state is ListState) 'status': state.status.name,
  },
  // A readable name in an obfuscated build; null: the type's own.
  nameOf: (bloc) => bloc is CartBloc ? 'CartBloc' : null,
  // Left out of the trail: the feedback sheet's own typing.
  skip: (bloc) => bloc is FeedbackFormCubit,
  // The observer the app already has gets every callback.
  observer: AppBlocObserver(),
);
```

A build with `--obfuscate`, and a release build for the web, minifies type
names: without `nameOf` a step then reads `fl changed` with the action
`bloc.fl`, and its `event` and `state` are as unreadable. A detail the app
names `event` or `state` replaces the type there. The
[package's README](../packages/noticebird_bloc/README.md) has the rules.

The observer reports no errors (below); `onError` is only passed on.

#### Another library

`BreadcrumbNames.typeName` names a type as a breadcrumb does (no type
arguments, no leading `_`, a freezed `_$…Impl` reduced to its case), never by
an object's text. Put in `details` only what you chose to show — a status
enum's name, a count — never a state's `toString()`:

```dart
// Riverpod 2 (Riverpod 3 passes a ProviderObserverContext instead):
// ProviderScope(observers: [TrailProviderObserver()], …)
final class TrailProviderObserver extends ProviderObserver {
  @override
  void didUpdateProvider(ProviderBase<Object?> provider, Object? previous,
      Object? next, ProviderContainer container) {
    Noticebird.addBreadcrumb(
      '${provider.name ?? BreadcrumbNames.typeName('${provider.runtimeType}')} changed',
      category: 'state',
    );
  }
}

// ChangeNotifier: in the notifier, where it changes.
void select(Mode mode) {
  _mode = mode;
  Noticebird.addBreadcrumb('Mode selected', category: 'ui', details: {'mode': mode.name});
  notifyListeners();
}
```

An error a bloc or a notifier catches is reported where it is caught, with
`Noticebird.captureException(error, stack, handled: true)`.

### Navigation

```dart
MaterialApp(
  navigatorObservers: [NoticebirdNavigatorObserver(tracksRouteTemplate: true)],
);
```

Each navigator needs its own observer (a router's `observers`). With
`tracksRouteTemplate: true` the observer also keeps the client's route
template (`setRouteTemplate`) on the topmost page of its navigator (a
`PageRoute`, past dialogs and sheets; a page whose name is no template leaves
none), so events and feedback
reports name the screen without the host setting a route. It is off by
default: turn it on for one navigator, the one that holds the app's pages. A route is
named by `describe`, when the host gives one — the place for a router's path
pattern — else by its `settings.name` when that is a template
(`NoticebirdClient.isRouteTemplate`: no query or fragment, no id-like
segment), else by its kind (`MaterialPageRoute`). The rule is one of shape: a
path whose segments are words (`/users/jdoe`) passes it, so an app that pushes
such names gives a `describe`.

## 4. Report and annotate

```dart
// Handled error — does not interrupt the user.
await Noticebird.captureException(
  error,
  stackTrace,
  severity: CrashSeverity.warning,
  handled: true,
  tags: {AllowedTag.feature: 'checkout', AllowedTag.operation: 'submit'},
  extra: {'retry_count': 2, 'checkout_phase': 'confirmation'},
);

// A breadcrumb: the one line a human reads is all it needs.
Noticebird.addBreadcrumb('List opened', category: 'ui');

// Optional: an action id, and details — extra lines under the step, each
// `name: value`.
Noticebird.addBreadcrumb(
  'Confirmed the checkout',
  action: 'checkout.confirm',
  category: 'ui',
  details: {'items': 3, 'express': true},
);

// Route context must be a template, never a raw id.
Noticebird.setRouteTemplate('/lists/:listId');
```

Use fixed `AllowedTag` keys for searchable dimensions such as feature,
operation, and component. Pass `groupingKey` (up to 8 short technical parts,
such as an error code and an operation) when the app knows better than the
stack which failures are one issue: Noticebird then groups every event of
the app with that key together, whatever its type or stack. Put bounded
diagnostic JSON in `extra`; sensitive keys and values are removed on the
device.

`details` are flat: at most 16, each name identifier-like (`items`,
`sync.pending`, at most 48 characters), each value a number (finite, at most
2^53), a boolean or a short identifier-like string (at most 64 characters, no
spaces). A name that names a credential, a health measure or an identity
(`password`, `heartRate`, `userId`, `phone`, `bsn`) is left out whatever its
value; so is a value that reads as one together with its name. Under
`regulatedStrict` every string goes. A step takes at most 512 bytes: its last
details go first, then the end of its message. What goes is counted, never
the event; an action or category outside its pattern is left out and the step
kept.

The rule for what goes where: the message is the sentence a human reads;
details are the facts you would want as a column — to compare, filter or
count; a value is never in both (`'Loaded the list'` with `{'status':
'loaded', 'items': 6}`, not `'Loaded 6 items'`). Give the steps of one kind
the same `action`: the console, the mail and the MCP then show what changed in
a step's details since the previous step with that action (`status: loading
→ loaded`). The details' shape is no privacy guarantee — a surname or a
postcode fits an identifier-like string — so keep user content out of a
breadcrumb, or scrub it in `beforeBreadcrumb`.

A build still on 0.7.0 keeps sending its old breadcrumbs (crash schema 5,
feedback schema 2); the platform converts them on arrival, the message from
the old `component` and `operation` tags, and shows them without change
markers.

Every breadcrumb, also the navigator's, passes the app's own
`beforeBreadcrumb` first: the place for its own scrubbing, of the message too.
It answers the step, changed or as it is, or `null` to leave it out (the
app's choice, not counted); one that throws leaves the step out:

```dart
await NoticebirdFlutter.start(
  // …
  beforeBreadcrumb: (step) => step.category == 'noise'
      ? null
      : TypedBreadcrumb(
          at: step.at,
          message: step.message.replaceAll(customerNumber, '…'),
          action: step.action,
          category: step.category,
          level: step.level,
          details: step.details,
        ),
);
```

`captureException` returns a `CaptureResult`: its `outcome` describes what
happened — `sent`, `deduplicated`, `queued` (transport failed, retained for
retry), `dropped` (could not be captured, or the platform refused it for
good, see `CrashTransport.send`), `ignored` (the capture filter declined it)
or `discarded` (crash uploads are off) — and its `eventId` is the id of the
event that stands for the error (this one when sent or queued, the earlier
one when deduplicated, `null` when nothing went). `client.eventIdOf(error)`
answers the same id later from the error alone, also for an error a global
handler captured. A capture the filter ignores is no capture: an error the
host reported at its own report point and rethrew keeps the id of that
report when a global channel sees it again.

The platform checks every crash event again when it arrives and refuses one
that is invalid. The client writes each event by the protocol's rules (the
limits are in the skill's
[privacy and limits reference](../skills/noticebird/reference/privacy-and-limits.md)):
what it can repair it repairs — a value cut, a tag, a breadcrumb or an
`extra` key left out — and an event it cannot write, such as one with a
session id the protocol refuses or over 64 KiB, is `dropped` on the device.

### One report per failure

When the app already reports some errors at a report point of its own (an
error library that reports each failure where it converts it, say), every
other channel must leave them alone. Configure the capture filter once; the
explicit captures, the global handlers and
`reportZoneError` all honour it, and the report point bypasses it:

```dart
await NoticebirdFlutter.start(
  // …
  shouldCapture: (error) => error is! MyDomainError,
);

// The one report point of those errors:
Noticebird.captureException(error, stack, handled: true, filtered: false);
```

A filter that throws counts as `true`.

### A dependency that failed

When an error is the failure of a service the app depends on — the database
timed out, the auth server answered 503 — and not a bug of the app's own,
declare it. Noticebird keeps one issue per place in the code, and shows the
issues whose events name the same failed service within a few minutes of
each other as one incident, notified once:

```dart
await Noticebird.captureException(
  error,
  stack,
  handled: true,
  dependency: const CrashDependency(
    name: 'database',
    failure: DependencyFailure.timeout,
    code: '57014',
  ),
);
```

- **`name`: the service that failed**, never the endpoint, the table or the
  call: `database`, `auth`, `payments`. The name is what bundles issues into
  one incident, so every failure of one service carries the same name (an
  app on Supabase names every failure of its database `database`). It is a
  service's name and nothing else: never a user, an account or any other
  personal value. A lowercase letter, then at most 47 lowercase letters,
  digits, `_`, `.` and `-` (`CrashDependency.namePattern`).
- **`failure`**, one of five:

  | `failure` | When |
  |---|---|
  | `timeout` | It did not answer in time. |
  | `unavailable` | It answered that it cannot serve now: an HTTP 503, an aborted transaction after a statement timeout (`25P02`), too many connections (`53300`). |
  | `connection` | No connection was made, or it broke: refused, reset, a name that did not resolve. |
  | `rateLimited` | It refused the call for its rate: an HTTP 429. |
  | `error` | Any other failure on its side, such as an HTTP 500. |

- **`code`** (optional): the dependency's own code for the failure, such as
  a SQLSTATE (`25P02`, `57014`) or an HTTP status (`503`); 1 to 8 letters and
  digits (`CrashDependency.codePattern`).

An error the app causes itself — a unique violation, a refused permission, a
request the service rejects as invalid — is no dependency failure: declare
none for it.

For the errors that reach the global handlers, map the client library's
exceptions once, with `dependencyOf`: every channel asks it, the explicit
captures without a `dependency` of their own included, and a `dependency`
passed to `captureException` wins over it. For Supabase:

```dart
await NoticebirdFlutter.start(
  // …
  dependencyOf: (error) => switch (error) {
    PostgrestException(code: '57014') => const CrashDependency(
      name: 'database',
      failure: DependencyFailure.timeout,
      code: '57014',
    ),
    PostgrestException(:final code?) when code == '25P02' || code == '53300' =>
      CrashDependency(
        name: 'database',
        failure: DependencyFailure.unavailable,
        code: code,
      ),
    TimeoutException() => const CrashDependency(
      name: 'database',
      failure: DependencyFailure.timeout,
    ),
    SocketException() => const CrashDependency(
      name: 'database',
      failure: DependencyFailure.connection,
    ),
    _ => null,
  },
);
```

A dependency never costs the event: one the protocol refuses is left out
and the event sent without it, as if none was passed. A `dependency` passed
to `captureException` throws an `ArgumentError` in a debug build instead, so
the mistake shows while you look; a `dependencyOf` that throws or answers an
invalid one gives the event none. One whose name or code reads as a phone
number, an id, an IP address or a credential is left out too. The
dependency is no part of an issue's grouping, and no part of the client's
deduplication.

## 5. Optional user identity (PII)

PII is only sent when your application explicitly calls `setUser` or
`setUserId`. All structured identity fields are accepted by default for
`privacyDefault` and `custom`; omitting these calls sends no identity:

```dart
Noticebird.setUser(CrashUser(id: currentUser.id, email: currentUser.email));

// On logout, clear both the identifier and any breadcrumbs from the
// previous session:
Noticebird.setUser(null);
Noticebird.clearBreadcrumbs();
```

Pass `pii: CrashPiiConfig(enabled: false)` to the start for a complete
client-side opt-out, or `allowedFields` to retain only selected identity
fields. `regulatedStrict` always removes identity, because selecting that
profile is the consumer's explicit no-PII policy choice.

Allowed PII fields are `userId`, `email`, `name`, and `ipAddress`. Identity must
never be placed in `extra`. Medical data and credentials remain forbidden in
every profile; there is intentionally no `sendMedicalData` option.

## 6. User feedback

`captureFeedback` sends a user's feedback report — a bug, an idea, anything
else — to Noticebird, where it is triaged apart from crashes. Its types are in
`package:noticebird_flutter/feedback.dart`, apart from the main library, so
they cannot clash with an app's own feedback classes. The start sends
feedback to the API at `apiUrl`; a start without an API URL, with one it
cannot send to, or without a usable key answers `FeedbackDisabled`.

The feedback sheet is the app's own. Take the moment when it opens — the
route template, the context diagnostics (`feedbackContextDiagnostics`), the host's own
diagnostics and when — so the report is about the screen and the state the
user was in, not the sheet; send it with the report:

```dart
import 'package:noticebird_flutter/feedback.dart';

// When the sheet opens:
final moment = Noticebird.feedbackMoment(
  diagnostics: {'sync': {'pending': 3}},   // optional: content-free values
);

// When the user sends:
final outcome = await Noticebird.captureFeedback(
  kind: FeedbackKind.bug,                  // bug, idea or other
  message: 'Sync keeps failing on Wi-Fi',  // the user's words
  moment: moment,                          // without one, taken now
  trigger: FeedbackTrigger.manual,         // optional: what opened the form
  screenshot: pngBytes,                    // optional: the picture's bytes
  contactEmail: email,                     // optional: only with consent
  relatedEventId: eventId,                 // optional: the crash it is about
);
```

Leave the sheet's own state out of the trail (`NoticebirdBlocObserver`'s
`skip`, or a condition in the observer you write), so the user's typing does
not push out the steps before it. The trail itself is taken at the capture. The moment's
route is the client's route template unless `feedbackMoment(routeTemplate:)`
names one; it is checked where the report is built, by
`NoticebirdClient.isRouteTemplate` and redacted as `setRouteTemplate`'s is: a
raw route throws in a debug build and is left out in a release build.
`Noticebird.captureFeedback` answers `FeedbackDisabled` while no client is
attached.

The client fills in the app, platform, locale, session, the user of `setUser`
and the newest breadcrumbs, redacted as in an event. The report's reporter is
that user as the app gives it: nothing checks it, so it is the app's claim,
not proof of who sent the report. `Noticebird.reportedContext`
(`client.reportedContext`) answers the app, the platform and the locale as a
report sent now carries them, for a sheet that shows the user what goes out
with the report; the SDK sends no device model. The message is redacted
on the device like an exception message. What the host passes is sanitised,
never refused:

- `screenshot` is PNG, JPEG or WebP by its bytes' signature; bytes of another
  type, or too many, are left out.
- the moment's `diagnostics` are content-free values in named groups: a
  boolean, a finite number, an enum (sent as its name), a `DateTime` (sent in
  UTC), a UUID or a short token. They follow the context groups, and a group
  of a context group's name is left out; a key or value the report does not
  take, and a group or value past the limits, is left out.

`feedbackContextDiagnostics` is asked when the moment is taken. With
`nativeCrashDiagnostics: true` a native crash carries its groups too, and it is
asked more often (§11).

The report then says what was left out in a diagnostics group of the
client's own, `noticebird` (`dropped_values`, `screenshot_dropped`, and
`moment_taken_at` for a moment passed in and taken before the capture); a
host's group of that name is
left out, and a debug build prints what went. `userContext` is what the app
tells about its user on purpose; the client checks its shape
(`FeedbackUserContext.check`) and sends it as given, unredacted: send only
what you mean to. Under `regulatedStrict` no user, user context or locale
is sent, so such a report carries no identity. The exact limits are in the
skill's [privacy and limits reference](../skills/noticebird/reference/privacy-and-limits.md).

`relatedEventId` names the crash a report is about: a `CaptureResult`'s
`eventId`, or `Noticebird.eventIdOf(error)` for the error an error
screen shows.

The outcome is sealed:

| `FeedbackOutcome` | Meaning |
|---|---|
| `FeedbackDelivered` | The platform has the report; `ticket.display` (such as `FB-12`) is for the reporter. `ticket` is `null` when the answer named none. |
| `FeedbackQueued` | It did not get through yet and waits in the offline store, under `reportId`. |
| `FeedbackDisabled` | No client is attached, or the client has no feedback config or no feedback transport (a start without an API URL, with one it cannot send to, or without a usable key). |
| `FeedbackRejected` | Not delivered, and never will be: `reason` (a `FeedbackRejection`) says why, `path` names the value at fault. |

`captureFeedback` never throws in a release build. A value the app passed that the report
refuses (an empty message, a contact address, a user context, a related event
id) throws an `ArgumentError` in a debug build, to show the mistake, and is
`FeedbackRejected(FeedbackRejection.invalidInput)` in a release build, its
`path` naming the value at fault (`$.contact.email`, say). A form can check a
contact address first with `FeedbackContact.isValid`, and a user context with
`FeedbackUserContext.check`.

### The feedback queue

A report that does not get through (no network, a server error, a rate limit)
is kept in the feedback store and answered `FeedbackQueued`. The client sends
it when it is due — after the platform's `Retry-After` or a backoff that
survives a restart — by itself, and at every flush (§8). It bounds the store,
evicting the oldest first (`FeedbackRejection.evicted`), and removes a report
too old to be accepted (`FeedbackRejection.expired`). Without a store, such a
report is `FeedbackRejection.noStore`.

`onFeedbackSettled` is told each kept report's end — delivered, or rejected
for good; without it a debug build prints a rejected one. A report delivered
or rejected at once is not told there: its outcome says so.

```dart
await NoticebirdFlutter.start(
  // …
  onFeedbackSettled: (settled) {
    // settled.reportId as FeedbackQueued named it; settled.outcome is
    // FeedbackDelivered or FeedbackRejected.
  },
);
final waiting = await Noticebird.pendingFeedbackCount;
```

### Code analysis of a report

A project linked to the app's GitHub repository can have Claude Code look for each
new report's cause in the code, in a workflow of that repository, and store the
analysis with the report: [`feedback-code-analysis/`](feedback-code-analysis/README.md).

## 7. Live debug sessions

While a live debug session is active, the deduplication window is bypassed
(every capture sends) and every `addBreadcrumb` call also streams immediately
as a synthetic event, so a support engineer can watch breadcrumbs arrive
without waiting for a real crash — no new transport or wire format involved.

```dart
Noticebird.startLiveDebugSession(
  sessionId: sessionId,
  expiresAt: DateTime.now().toUtc().add(const Duration(minutes: 15)),
);
// ... later, or automatically once expiresAt passes:
Noticebird.stopLiveDebugSession();
```

Eligibility, tokens, and TTL policy are entirely the host app's concern — the
client only tracks whether a session id is active until `expiresAt`. Wire
`startLiveDebugSession`/`stopLiveDebugSession` to whatever mechanism your
platform uses to authorize a session (for example a server-controlled
allowlist your app polls).

## 8. The offline queues

When the transport fails, events are queued (bounded by the client's
`maxPendingEvents`) and persisted in the crash store; a feedback report that
does not get through waits in the feedback store (§6). The start keeps both in
the app's support directory, as `FileCrashOfflineStore` and
`FileFeedbackOfflineStore`: unencrypted, so there are none under
`regulatedStrict`, and none on the web, which has no file system, or in a
`background` start. Without a crash store an event that did not get through is
kept in memory only.

The start flushes at start, each time the app comes back to the foreground,
and when the connection returns. A flush asked while one runs runs again
after it. A stored event is sent again as the text the client wrote; an entry
without an event id is discarded. While crash uploads are off the stored
queue is kept, for a later build that uploads.

Pass your own `crashStore` and `feedbackStore` where the default ones do not
fit — an encrypted one under `regulatedStrict`. The SDK never derives or
hardcodes an encryption key, so encryption is supplied by your platform
keystore adapter:

```dart
final class KeystoreOfflineStore implements CrashOfflineStore {
  @override
  bool get isEncrypted => true; // backed by Keychain/Keystore/WebCrypto

  @override
  Future<void> write(List<String> canonicalEnvelopes) async { /* replace */ }

  @override
  Future<List<String>> read() async { /* what the last write left */ }
}
```

The client calls one method of a store at a time, and writes the queue back
right after each `read`: a `read` keeps what it read, so a process that ends
in between loses nothing. `regulatedStrict` refuses an unencrypted store.

## 9. Privacy profiles

Every profile sanitizes on the device. Messages, breadcrumb messages, tag
strings, `extra` string values and the grouping key lose emails, JWTs,
bearer/token/secret/password/api-key/authorization patterns, UUIDs, phone
numbers, IPv4 addresses and health values (the protocol's
`PrivacyPatterns`); a breadcrumb detail that holds one is left out instead
(§4); tag strings are cut to 100 characters, breadcrumb messages to 200;
and only the app's stack frames are kept: `package:` frames and, in a web
build, the frames of the compiled dart2js script with its file name alone,
never its host or path.

- `privacyDefault` is that.
- `regulatedStrict` changes four things in an event, and only those: the
  exception message is the error type alone, `extra` is empty, no user is
  sent, and no breadcrumb detail that is a string. The platform, by the
  project's own profile, refuses an event whose breadcrumb message still
  holds a match, and leaves such a step out of a feedback report. It also refuses an unencrypted store (§8), sends no user, user
  context or locale with a feedback report (§6), and keeps no trail and no
  diagnostics for a native crash (§11).
- `custom` supports project-specific privacy policies, but still never permits
  medical data or secrets. Use `CrashPiiConfig` to filter or disable explicitly
  supplied identity fields on the client.

Redaction on the device is the first line, not the only one: the platform
checks every event again when it arrives.

## 10. Testing

`package:noticebird_flutter/testing.dart` (`package:noticebird/testing.dart`
outside Flutter) holds `NoticebirdRecorder`: a real client whose events are
recorded instead of sent, without a network. Its client builds, sanitizes and
encodes each event as the app's does, asks the `shouldCapture` and
`dependencyOf` you give it as the app's client does, and does not
deduplicate, so a test sees a report made twice. The app's code and the navigator observer report to it
as they do in the app:

```dart
import 'package:noticebird_flutter/testing.dart';

final recorder = NoticebirdRecorder(shouldCapture: myCaptureFilter)..attach();
addTearDown(recorder.close); // closes it, and detaches it from the facade
// MaterialApp(navigatorObservers: [NoticebirdNavigatorObserver(client: recorder.client)])

final error = StateError('boom');
await ListLoader(reporter: recorder.client, load: () => throw error).load();
final event = recorder.events.single; // the event as the client posts it
expect(event['handled'], isTrue);
expect((await recorder.eventOf(error))?['eventId'], event['eventId']);
```

An event reaches the recorder while its capture runs, before the capture's
future completes. `recorder.transport`, a `RecordingCrashTransport`, goes
into a client a test builds itself (`NoticebirdClient(config: …, transport:
…)`); it keeps each event's canonical JSON (`sent`) and the decoded events
(`events`).

A test that calls `NoticebirdFlutter.start` ends with
`await NoticebirdFlutter.resetForTesting()`, which closes it — a start still
under way included — so the next test starts anew. `Noticebird.detach()`
resets the facade.

The recorder sends no feedback. For feedback, build a client with a fake
`FeedbackTransport` in its `FeedbackConfig`: the client hands `submit` the report as
`FeedbackReport.toJsonString` wrote it, validated already; decode it to
assert on its fields, and answer a `FeedbackAccepted`, or a
`FeedbackTransient` to see a report queued. The example's smoke test does
this for its feedback button.

The reporter guarantees zero-crash behavior: capture, transport, queue, and
flush failures are swallowed and never propagate into the host application.

## 11. Native crashes (`noticebird_native`)

A process that dies underneath the Dart isolate — a signal or Mach-exception
crash in the engine, a plugin, Dart AOT code or a system library; an uncaught
Objective-C or JVM exception; a watchdog or ANR kill; a foreground
low-memory kill — never reaches a Dart handler. The operating system keeps a
report of it; `noticebird_native` reads that report on a later launch and
the client delivers it as a crash event with a `native` block.

### Opt in: one argument

Add `noticebird_native` beside `noticebird_flutter`, at the same tag (§1).

```dart
await NoticebirdFlutter.start(
  // …
  nativeCrashes: NativeCrashCapture(), // hangs: true, diskWrites: false,
                                       // includeDebugBuilds: false
);
```

- The start delivers the reports of earlier runs: it runs in the engine that
  shows the UI. A `background: true` start only records its run, since a
  headless engine may have seconds to live.
- Pass `nativeCrashes` to every engine's start. Each engine with a collector
  records its run (session, app, platform, route, trail); only the UI start
  delivers. A crash inside a headless background run is attributed to that
  run.
- While crash uploads are off, no report is claimed: a later build that
  uploads still sends them.

### What is captured

| | Captured | Not captured |
|---|---|---|
| iOS 15+ | MetricKit crash diagnostics (signals, Mach exceptions, uncaught Objective-C/Swift exceptions, watchdog kills `0x8badf00d`) and hang diagnostics; with `diskWrites: true` disk-write exceptions | Out-of-memory (jetsam) kills; crash-on-launch loops (likely never delivered); iOS 14 and older (inert). iOS 17.2–17.5 has a reported MetricKit bug that withholds diagnostics on relaunch. |
| Android 11+ (API 30) | Native crashes (from API 31 with the tombstone's frames), ANR kills (main thread), low-memory kills while foreground or visible, and a `SIGKILL` in the foreground as a probable low-memory kill (what some vendors' low-memory killers leave instead) | Background low-memory kills (normal lifecycle), other signals, user-requested and self exits |
| Android, every API level | Uncaught JVM exceptions, through a handler that chains to whatever was installed before | Native crashes and ANRs below API 30 |
| iOS and Android | Hangs of the main thread in the foreground (below) | Hangs shorter than two seconds, or in the background |
| Web, desktop | — (the collector is inert) | |

Nothing of it runs inside the crashing process except the JVM handler, which
writes one bounded record and always calls the previous handler. Debug builds
are excluded by default (`includeDebugBuilds: false`): a debug build run
outside the debugger crashes on JIT code by design, and a crash of a debug run
is dropped even when a later release run delivers it.

### Hangs

Flutter runs Dart on the main thread, so an endless loop in Dart, a long
synchronous call and a blocked platform thread are the same thing: an app that
answers nobody. While the app is in the foreground, the collector asks the main
thread every half second, from a thread of its own, to answer. No answer for two
seconds is a hang.

- **The app recovers**: one event of kind `hang` with how long it lasted, a
  warning. The watch reports at most three a run.
- **The app is ended in the hang** (a watchdog kill, an ANR, a crash, the user
  who swipes it away): the crash event of that run says when the hang began and
  how long it had lasted (`mainThreadHang`). When the system reports nothing, the
  hang itself becomes the event: at the next start on Android; on iOS a day after
  the next start, since MetricKit may still deliver, or sooner when the app was
  started four times since.
- **One hang, one event.** Where the system reports the same hang, its report
  goes first, since its stack says more: on Android an ANR, on iOS MetricKit's
  hang diagnostic. A hang the app recovered from therefore waits on iOS too, for
  the same day after the next start.
- **The stack.** An ANR's holds the native frames too, Dart's among them. The
  watch's own on Android holds the Java and Kotlin frames only: a hang in Dart
  shows the frames that called the engine. On iOS the watch takes no stack: it
  would have to stop the main thread to walk it, and a thread stopped while it
  holds a lock the walk needs leaves the app hanging for good. There the stack
  comes from MetricKit, and a hang only the watch saw has none.
- **The steps before it** are in the trail, up to at most 500 ms before the main
  thread stopped answering. The route and the trail are the run's last ones: of a
  hang the app recovered from, they may be from after it.
- **Time the whole process stood still** (suspended, or stopped in a debugger) is
  no hang and is not counted.

`NativeCrashCapture(hangs: false)` turns the watch off on both platforms, and
MetricKit's hang diagnostics with it. Crashes, watchdog kills and ANRs are
reported either way, then without `mainThreadHang`.

### What a native event carries

- `severity: fatal`, `handled: false` for crashes and kills; `warning`,
  `handled: true` for hangs and disk writes.
- A fixed exception type (`EXC_BAD_ACCESS/SIGBUS`, `SIGSEGV`, the exception
  class, `WatchdogTermination`, `ApplicationNotResponding`, `LowMemoryKill`,
  `ProbableLowMemoryKill` for a foreground `SIGKILL` (its `native` block names
  the signal; a confirmed kill names none), `Hang`, `DiskWriteException`) and a message composed from enumerated fields;
  an exception's own message goes through the sanitizer. Under
  `regulatedStrict` the message is the type.
- The **crashed run's** app, platform, session, route and trail — not the
  current run's; the app may have been updated since. A hang the app lived
  through may be delivered by the run it happened in, and then carries that
  run's. A report with a process
  id (iOS 17 and later, Android) belongs to the run with that id; when the
  device no longer knows that run, the event goes without a route and a trail.
  A report that matches no known build is dropped rather than filed under the
  wrong release.
- The **trail of the whole run**: also the steps an earlier event of that run
  carried, up to at most 500 ms before the end, a run stuck in an endless loop
  included. At most 50 steps and 10 KiB: the last two steps of each of the ten
  actions seen last come first, then the newest steps, so one state holder that
  keeps emitting never pushes out the last state of the others.
- **When it happened**: on Android the time of the crash. MetricKit (iOS)
  dates a report by the start of the period it covers, which can lie before
  the crash and before the run itself: such an event says
  `occurredAtEstimated`. `lastAliveAt` is the last moment the run is known to
  have lived: the last sign of the hang watch, every five seconds in the
  foreground, or when the SDK last wrote down its state (at a step, a change of
  route or a change between foreground and background), or its start. An app
  that did nothing for a while in the background, or without the hang watch, may
  have lived longer. It is absent when the crashed run is not known, or lives
  on after a hang.
- **Why it ended**, for a crash on iOS: `termination` says whether the system
  gave a reason and whether the SDK could read its code (`recognized`, with
  the `terminationCode`; `unrecognized`; `missing`), and names the reason's
  namespace (`FRONTBOARD`, `SIGNAL`). The reason's own text stays on the device.
  A report an SDK before 0.11.0 stored has no `termination`.
- `native`: kind, source, Mach exception, signal, codes, and the crashed
  thread's frames as image offsets with each image's file name, debug id,
  architecture and in-app flag. No absolute addresses, registers, other
  threads, log buffers, full paths or identity — ever. No `user` or `extra`.
- `diagnostics`, only with `nativeCrashDiagnostics: true` (below).
- A deterministic event id derived from the report, so a resend is a replay for
  Noticebird: one crash, one event. Native reports bypass the deduplication
  window, are capped at 10 per launch, and `shouldCapture` is asked with the
  `NativeCrashRecord`.

On the device the collector keeps an inbox (≤ 20 reports, hangs and disk writes
the first to go, ≤ 30 days, deleted once delivered) and a run ledger (≤ 5 runs, ≤ 16 KB per engine), both in
app-private storage excluded from backups; under `regulatedStrict` no trail and
no diagnostics are persisted. When the host stops starting native capture (the argument is
removed), the native side purges both after three launches without it.

### The app's own state with a crash

The groups an app gives for a feedback report (`feedbackContextDiagnostics`,
§6) say what the app was doing: a sync queue, the state of a connection. One
setting sends the same groups with a native crash:

```dart
await NoticebirdFlutter.start(
  // …
  nativeCrashes: NativeCrashCapture(),
  nativeCrashDiagnostics: true, // off by default
  feedbackContextDiagnostics: () => {
    'sync': {'pending': queue.length, 'online': network.isOnline},
  },
);
```

- **What leaves the device**: every value in those groups that is a boolean, a
  finite number, an enum's name, a timestamp, a UUID or a token of at most 64
  characters without spaces, with the names of the groups and keys. It goes
  without anyone pressing send, with every native report: a hang and a disk write
  as well as a crash. The SDK checks the shape of a value, not its meaning: an
  account number or a surname is a token too. Put nothing in the groups that must
  not be sent.
- **Which moment**: the groups are written down with the run's route and trail,
  so they are as the app gave them at its last step, change of route or change
  between foreground and background, up to 500 ms before the end. A change of
  state without one of these is not seen.
- **The callback is asked** each time the run is written down: at most twice a
  second while steps come in, and at a change between foreground and background.
  It runs on the main thread: answer what is at hand. The first time is right
  after the start, when the app's services may not exist yet: leave their groups
  out then, and never create a service in it. One that throws costs the groups of
  that moment, nothing else.
- **At most 4 KiB**, a quarter of a feedback report's room: the last groups go
  first, so give the ones that matter for a crash first. The group `noticebird`
  counts what was left out (`dropped_values`), as in a report.
- **Never under `regulatedStrict`**: the callback is not asked for it and nothing
  is stored or sent. A project whose own profile is `regulatedStrict` refuses an
  event with diagnostics, so give the start that profile too.
- **Turning it off** also holds for the runs before: what an earlier run stored
  is not sent, and is deleted with that run. Only an event that was already made
  and is waiting to be sent goes as it is.

A crash whose run is not known, or in which no Dart ran, has none. A client you
build yourself takes `NoticebirdConfig.nativeCrashDiagnostics` and
`FeedbackConfig.contextDiagnostics`.

### What you must declare

The reports are personal data (Apple DTS confirms MetricKit is not gated by the
"Share With App Developers" setting): declare **Crash Data** in the App Store
privacy details (not linked to identity, not used for tracking, app
functionality) and **Crash logs** in Google Play's Data safety form. With
`nativeCrashDiagnostics`, what your groups hold is part of it. The
plugin ships a privacy manifest declaring crash data collection and uses no
required-reason API.

### Symbols

A native frame arrives as an image, its debug id and an offset. What turns
the two into a function and a line is the build's **symbol files**: the dSYMs
of an iOS app, the unstripped libraries of an Android one, R8's mapping, and
those of Flutter's own engine. They exist only where the build ran, so upload
them there, for every build you release.

Add the command next to the other packages of §1, for development only:

```yaml
dev_dependencies:
  noticebird_cli:
    git:
      url: https://github.com/noticebird/noticebird-dart.git
      ref: v0.11.0
      path: packages/noticebird_cli
```

After the build, in the folder of the app, run it with the project's
**upload key** (`noticebird_sk_…`, made in the project's settings; not the
key the app sends with) in the environment:

```yaml
- run: flutter build appbundle
- run: dart run noticebird_cli upload-symbols --platform android
  env:
    NOTICEBIRD_UPLOAD_KEY: ${{ secrets.NOTICEBIRD_UPLOAD_KEY }}
```

It reads every binary out of the app as it is shipped, finds the symbols of
each by debug id, waits until Noticebird has checked them, and exits with an
error when one is missing. `--dry-run` shows what it would do, without a key.

A Flutter app's own settings are enough for most builds. Check these:

- **iOS**: Debug Information Format of the Release configuration is "DWARF
  with dSYM File" (`DEBUG_INFORMATION_FORMAT = dwarf-with-dsym`), as
  `flutter create` sets it.
- **Android, Flutter before 3.42**: build with
  `--extra-gen-snapshot-options=--no-strip`. Gradle still strips the app; the
  Dart code's symbols stay in the build folder.
- **`--split-debug-info`** is not needed, and it costs something: the Dart
  errors of such a build arrive without stack frames. For an app that uses it
  (`--obfuscate` requires it), write to a folder below `build/`, or name the
  folder with `--symbols`.
- **R8**: nothing to add; the command asks for `mapping.txt` when the build was
  minified.

A framework or library whose maker ships no symbols is accepted by name with
`--accept-missing`. Not covered are source maps of a web build and the names
`--obfuscate` gives to Dart types. The options are in the
[README of `noticebird_cli`](../packages/noticebird_cli/README.md).

### Testing

The collector is an interface, `NativeCrashCollector`: inject a fake that
returns `NativeCrashBatch`es into a client of your own and assert the events
your transport receives. `packages/noticebird_native/example` is a native
crash lab with deliberate crashes for device and emulator smokes.

## 12. The client without the start

`noticebird` is the pure-Dart client the start makes. A program outside
Flutter, or a host that owns every part of the wiring, builds it itself:

It depends on `noticebird` and `noticebird_protocol` from the repository, at
the release's tag (§1, without `noticebird_flutter`).

```dart
final transport = CrashHttpTransport(
  apiUrl: CrashHttpTransport.hostedApiUrl,
  publishableKey: 'noticebird_pk_...',
);
final client = NoticebirdClient(
  config: NoticebirdConfig(
    privacyProfile: CrashPrivacyProfile.privacyDefault,
    app: AppMetadata(
      name: 'my_tool',
      version: '2.3.0',
      build: '481',
      release: 'my_tool@2.3.0+481',
    ),
    offlineStore: FileCrashOfflineStore(directory), // optional
    feedback: FeedbackConfig(                        // optional
      transport: FeedbackHttpTransport.of(transport),
    ),
  ),
  transport: transport, // optional: without one, crash uploads are off
);
Noticebird.attach(client);
```

Such a host installs its own error handlers, calls `flush()` when it wants
what waits sent (a kept feedback report is still drained when it is due),
calls `reportNativeCrashes()` from the engine that shows the UI, and
`close()` when it is done. A client without a `transport` uploads no crash
events: a capture is `discarded`, the stored queue is kept and native reports
stay unclaimed, while the trail, the user and the route are still kept for
feedback. A `FeedbackConfig` without a `transport` sends no feedback
(`FeedbackDisabled`), and the rest of it is still checked. The config's other
knobs:

| Field | Default | Notes |
|---|---|---|
| `maxBreadcrumbs` | 50 | 0–50; the breadcrumbs one event carries: the newest that no sent event carried yet. |
| `breadcrumbBuffer` | `maxBreadcrumbs` | `maxBreadcrumbs`–200; the breadcrumbs kept in memory for `recentBreadcrumbs`. |
| `maxPendingEvents` | 50 | 0–200; bounds the in-memory/offline retry queue. |
| `deduplicationWindow` | 1 minute | A repeat inside the window (the same grouping key, or the same type and top app frames, line numbers aside) is `deduplicated`. |
| `sessionIdFactory` | `NoticebirdConfig.processSessionId` | One id per app run; pass your own only when a session means something else. |
| `locale` | none | The app's locale for each feedback report. |
| `nativeCrashDiagnostics` | `false` | Sends the groups of the feedback config's `contextDiagnostics` with a native crash too; §11. |
| `feedback` | none (off) | `FeedbackConfig` from `package:noticebird/feedback.dart`: transport, `offlineStore`, `onSettled`, `contextDiagnostics`. |
