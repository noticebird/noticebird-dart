# noticebird_flutter

Noticebird for a Flutter app: privacy-safe crash reporting, breadcrumbs,
offline delivery and user feedback, started with one call.

The packages are not on pub.dev: depend on them from the repository at the
release's tag, as [Depend on the SDK](../../docs/integration.md#1-depend-on-the-sdk)
shows. An app that wants native crashes too follows
[the shortest path](../../docs/integration.md#the-shortest-path) there.

## The whole integration

```dart
import 'package:noticebird_flutter/noticebird_flutter.dart';

Future<void> main() async {
  await NoticebirdFlutter.start(
    apiUrl: CrashHttpTransport.hostedApiUrl,
    publishableKey: 'noticebird_pk_…', // your project's; it can only send
    appName: 'my_app',
    appPackages: {'my_app'}, // the name in your pubspec.yaml
  );
  runApp(const MyApp());
}

// Anywhere in the app, through the facade:
Noticebird.addBreadcrumb('List opened', category: 'ui');
await Noticebird.captureException(error, stack, handled: true);
```

`appPackages` names the packages that are the app's own code, those of its local
packages included, so a report points at the first line of a stack that is
yours, past those of Flutter and of the packages you use.

The start makes the client and attaches it to the `Noticebird` facade,
installs the global error handlers, keeps what does not
get through in the app's support directory, and sends what waits at start,
each time the app comes back to the foreground and when the connection
returns. It records the system's memory pressure in the trail (a warning
step `memory_pressure`, at most one a minute). It reads the app's version and build and the platform's locale
itself. It never fails on the platform and never hangs: a plugin that throws
or does not answer within `NoticebirdFlutter.platformReadTimeout` is done
without.

Navigation becomes breadcrumbs with an observer on each navigator; on the
one that holds the app's pages, `tracksRouteTemplate: true` also keeps the
client's route template on the topmost page (past dialogs and sheets; a
page whose name is no template leaves none), so events and feedback reports name their screen
without the host setting a route:

```dart
MaterialApp(
  navigatorObservers: [NoticebirdNavigatorObserver(tracksRouteTemplate: true)],
);
```

A route is named by its `settings.name` when that is a template
(`/lists/:listId`; `NoticebirdClient.isRouteTemplate`), else by its kind
(`MaterialPageRoute`, `PopupMenuRoute`). The rule is one of shape: a path with a query or an
id-like segment never passes, a path of words (`/users/jdoe`) does. A router
that knows its path patterns, or an app that pushes such names, names its
routes with `describe`.

### A feedback sheet

The sheet is the app's own; the SDK has no widgets. Take the moment when the
sheet opens, so the report is about the screen and the state the user was in,
and send it with the report. The app's own diagnostics go into the moment:

```dart
import 'package:noticebird_flutter/feedback.dart';

// When the sheet opens:
final moment = Noticebird.feedbackMoment(
  diagnostics: {'sync': {'pending': 3}}, // optional: content-free values
);

// When the user sends:
final outcome = await Noticebird.captureFeedback(
  kind: FeedbackKind.bug,
  message: text,
  moment: moment,
  screenshot: pngBytes, // optional: PNG, JPEG or WebP bytes
);
```

Leave the sheet's own state out of the trail (`NoticebirdBlocObserver`'s
`skip`, or a condition in the app's own observer), so the user's typing does not push out the steps that led to the
report.

`captureFeedback` never throws in a release build (in a debug build, input
the report refuses throws an `ArgumentError`, to show it); its
`FeedbackOutcome` says what became of the report, `FeedbackDisabled` while
no client is attached. The feedback types are in `package:noticebird_flutter/feedback.dart`,
apart from the main library, so they cannot clash with an app's own.

## The start's options

`appName` is required. The start sends to the API at `apiUrl`, its base
(`CrashHttpTransport.hostedApiUrl` for the hosted API, or a staging,
self-hosted or proxied one such as `https://example.com/noticebird`; the SDK
adds its own routes), with `publishableKey`. Without both — either absent or
empty (a missing `--dart-define`), or one that cannot work — it starts a
client that uploads nothing and sends no feedback; a debug build prints why.
The SDK never picks an API by itself.

| Concern | Options |
|---|---|
| Where it sends | `apiUrl` and `publishableKey` (above), `httpClient` (the host's HTTP stack), `uploadCrashes` (`false`: crash events are discarded, feedback is still sent) |
| What an event carries | `appPackages` (above; at most 16, and a wrong name throws in a debug build and is left out in release), `privacyProfile`, `pii`, `shouldCapture`, `dependencyOf` (the service an error is the failure of, as a `CrashDependency`), `breadcrumbBuffer`, `beforeBreadcrumb` (the app's own scrubbing of every breadcrumb; `null` leaves one out) |
| Feedback | `onFeedbackSettled`, `feedbackContextDiagnostics` (groups of the app's state taken with each report's moment) |
| The app's state with a crash | `crashDiagnostics` (off by default): the groups of `feedbackContextDiagnostics` with a Dart error and a native crash too, never under `regulatedStrict`. The callback is then asked in the middle of what failed: answer what is at hand |
| Native crashes | `nativeCrashes`: `NativeCrashCapture()` of `noticebird_native` |
| Storage | `crashStore`, `feedbackStore`: the host's own stores in place of the default ones |
| What it installs | `installErrorHandlers` |
| Engine | `background` |

`start` answers a `NoticebirdFlutter` with the `client`, the
`platformReadFailures` (each `PlatformReadFailure` a read it went on
without — `packageInfo` or `supportDirectory` — with its `error` and
`stackTrace`, for a host that reports them) and `close()`, which puts back
what the start installed (only while it is still the start's), stops the watch
for hangs and detaches the client; the `httpClient` stays the host's. A later `start` makes a client
of its own on the same stores: do not use the old `client` after `close()`. A second `start`, also one made
while the first is starting, answers the first. It throws an `ArgumentError`
only for an argument no start can work with, such as an `appName` the
protocol refuses or an unencrypted store under `regulatedStrict`, and in a debug
build for a name in `appPackages` that is no package's.

### A background engine

A headless engine (a background task) starts with `background: true` and the
same arguments: its client reports, but it delivers nothing of earlier runs,
flushes nothing by itself and keeps no store, since two engines must not share
one. An event it cannot send is kept in memory only.

### A zone of the host's own

The start installs no zone: `PlatformDispatcher.onError` catches what nothing
else does. A host that runs its app in a guarded zone of its own reports from
it with `reportZoneError`:

```dart
runZonedGuarded(() async {
  await NoticebirdFlutter.start(apiUrl: api, publishableKey: key, appName: 'my_app');
  runApp(const MyApp());
}, NoticebirdFlutter.reportZoneError);
```

### Error handlers the host keeps

The start installs `FlutterError.onError` and `PlatformDispatcher.onError`,
each chained to the handler it replaces. A host whose own handlers stay in
place passes `installErrorHandlers: false` and reports from them with
`Noticebird.captureException`.

### State management

This package knows no state-management library. For blocs and cubits,
[`noticebird_bloc`](../noticebird_bloc) records every state change and every
failure as a breadcrumb with one line. With another library an app does so with a few
lines in the observer that library has; see the `noticebird` skill or
[`docs/integration.md`](../../docs/integration.md) for Riverpod and
`ChangeNotifier`. `BreadcrumbNames.typeName` names a type the way a
breadcrumb does, never by an object's text.

## On the web and under `regulatedStrict`

There are no default stores on the web, which has no file system, and none
under `regulatedStrict`, whose stores must be encrypted: pass your own
`crashStore` and `feedbackStore` there. Without one an event that did not get
through is kept in memory only, and a feedback report is
`FeedbackRejected(FeedbackRejection.noStore)`.

## Testing

`package:noticebird_flutter/testing.dart` holds `NoticebirdRecorder`, a real
client that records its events instead of sending them. The app's own code
reports to it as in the app:

```dart
import 'package:noticebird_flutter/testing.dart';

final recorder = NoticebirdRecorder(shouldCapture: myFilter);
await ListLoader(reporter: recorder.client).load(); // reports a handled error
expect(recorder.events.single['handled'], isTrue);
```

A test that calls `NoticebirdFlutter.start` ends with
`NoticebirdFlutter.resetForTesting()`, which closes it, a start still under
way included; `Noticebird.detach()` resets the facade.

## Dependencies

`noticebird` (the pure-Dart client, re-exported), `path_provider` (the
support directory), `package_info_plus` (the version and build),
`connectivity_plus` (the connection's return) and `http`.

Full guide: [`docs/integration.md`](../../docs/integration.md). A runnable app:
[`example/`](example).
