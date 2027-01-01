## 0.11.1

Moves with `noticebird_native` 0.11.1. No change in this package.

## 0.11.0

Moves with `noticebird` 0.11.0 and `noticebird_protocol` 0.11.0: crash events
are of schema 8, which only a platform that reads it accepts.

- `NoticebirdFlutter.start(appPackages: {'my_app'})` names the Dart packages that
  are the app's own code, so a report of a Dart error points at its first line there
  (`NoticebirdConfig.appPackages`).
- `NoticebirdFlutter.start(crashDiagnostics: true)` sends the groups of
  `feedbackContextDiagnostics` with a crash event too: with a Dart error as they
  are when it is captured, with a native crash as the crashed run last had them.
  No second callback. Off by default, never under `regulatedStrict`
  (`NoticebirdConfig.crashDiagnostics`).
- `NoticebirdNavigatorObserver` names a route of a private class without its
  leading `_` (`_PageBasedMaterialPageRoute`, `_PopupMenuRoute`). Until now such a
  step lost its `route`, so the trail did not say which screen was shown.
- `close()` stops the native capture's watch for hangs too. A native crash after
  it is still reported by a later start.
- Breaking, through what this package re-exports, and only for a host that uses
  one of them: `FeedbackDiagnostics` is `DiagnosticGroups`, a `switch` over
  `NativeReportSource` needs a case for `hangWatch`, and `update` of an own
  `NativeCrashCollector` takes a function and it needs a `stop`. The changelogs of `noticebird` and
  `noticebird_protocol` say what to write.

## 0.10.1

- The example imports `package:material_ui/material_ui.dart`, since Flutter
  3.50 deprecates `package:flutter/material.dart` and `flutter analyze`
  failed on it. No change to the package.

## 0.10.0

- The start records the system's memory pressure in the trail:
  `WidgetsBindingObserver.didHaveMemoryPressure` (Android's `onTrimMemory`
  and `onLowMemory`, iOS's `didReceiveMemoryWarning`) becomes the step `The
  system reported memory pressure`, action `memory_pressure`, category
  `system`, level warning, through `beforeBreadcrumb` and the trail's
  sanitization like every step. At most one a minute, since Android trims
  in bursts; a background start records it too. `close` stops it.

## 0.9.1

Moves with `noticebird_native` 0.9.1, which builds with the iOS 27 SDK. No
change in this package.

## 0.9.0

Moves with `noticebird` 0.9.0 and `noticebird_protocol` 0.9.0: crash events
are of schema 7, which only a platform that reads it accepts.

Changes:

- `NoticebirdFlutter.start(dependencyOf:)` (the client's
  `NoticebirdConfig.dependencyOf`): the service an error is the failure of,
  for the error handlers, `reportZoneError` and every capture without a
  `dependency` of its own.

## 0.8.0

Moves with `noticebird` 0.8.0 and `noticebird_protocol` 0.8.0.

Breaking changes:

- No state management in the SDK: the `bloc` dependency goes, and with it
  `NoticebirdBlocObserver`, `UntracedBloc`, `BlocErrorReport`,
  `captureBlocError`, the start's `observeBlocs` and `blocObserver`,
  `NoticebirdFlutter.blocObserver` and the feedback report's `blocs`
  diagnostics group. An app turns its state changes into breadcrumbs in
  the observer its library has (the `noticebird` skill shows bloc,
  Riverpod and `ChangeNotifier`), with `BreadcrumbNames.typeName` for a
  type's name, and reports a caught error with `captureException`.
- `NoticebirdNavigatorObserver` writes `Opened page`, `Closed dialog`, …
  (actions `route.push`, `route.pop`, `route.replace`, `route.remove`,
  category `navigation`), with the route on top after the step as the
  detail `route` and the one before it as `from`, for every step alike: a
  route removed or replaced below the top leaves both the top.

Changes:

- `NoticebirdFlutter.start(beforeBreadcrumb:)` (the client's
  `NoticebirdConfig.beforeBreadcrumb`) and
  `start(feedbackContextDiagnostics:)` (`FeedbackConfig.contextDiagnostics`).

## 0.7.0

Moves with `noticebird` 0.7.0 and `noticebird_protocol` 0.7.0.

Breaking changes:

- `NoticebirdFlutter.start` loses `reporterAssertion` and
  `requireVerified`: a report's reporter is who the app says its user is,
  as the app gives it.
- Through `noticebird` 0.7.0: `FeedbackDelivered.verified`,
  `FeedbackRejection.unverified` and `FeedbackAssertionRefused` are
  removed, feedback reports are of schema 2, and a report a client before
  0.7.0 kept offline is deleted on the device rather than sent.

## 0.6.0

Moves with `noticebird` 0.6.0 and `noticebird_protocol` 0.6.0.

Breaking changes:

- The removals of `noticebird_protocol` 0.6.0, which this package
  re-exports: `CrashEvent.maxTags`, `TypedBreadcrumb.maxDataTags`,
  `CrashEvent.userId` and `CrashEvent.userIdPattern`. `setUserId` is
  unchanged.

Fixes:

- Through `noticebird` 0.6.0: a breadcrumb the protocol refuses, such as a
  manual one whose action is `Route.Push`, is left out of a crash event
  alone instead of dropping the event.

## 0.5.0

Breaking changes:

- `NoticebirdFlutter.start` takes the API's base, `apiUrl`, in place of
  `endpoint`, and `publishableKey` is optional. Without both an `apiUrl`
  and a `publishableKey` — either absent or empty, or one that cannot work
  — the start makes a client that uploads nothing and sends no feedback:
  the SDK no longer sends to the hosted API by default. Migrate by passing
  `apiUrl: CrashHttpTransport.hostedApiUrl` (or your API's base, without
  `/v1/envelope`). A build that must not send now leaves out `apiUrl` or
  `publishableKey`; an empty one still sends nothing.

Changes:

- `NoticebirdBlocObserver.traces(bloc)`, a protected hook: whether a bloc's
  events and changes leave a breadcrumb, by default every bloc but an
  `UntracedBloc`. A subclass leaves a marker of its own out of the trail by
  overriding it, instead of `onEvent` and `onChange`; that bloc's errors
  are still captured and it is still counted.
- `NoticebirdFlutter.resetForTesting()` closes what `start` started, a start
  still under way included, so a test's next start starts anew.
- `package:noticebird_flutter/testing.dart` re-exports `noticebird`'s test
  support: `NoticebirdRecorder`, to which the SDK's bloc observer reports
  without a network.

## 0.4.0

First release: a Flutter app's whole integration with Noticebird.

- `NoticebirdFlutter.start` makes the client from a publishable key and the
  app's name, attaches it to the `Noticebird` facade, and wires what each app
  wired itself: the global error handlers, chained to the ones they replace;
  `Bloc.observer`, beside the observer it found; the app's version and build
  and the platform's locale; offline stores in the support directory (none
  on the web, under `regulatedStrict` or in a `background` start); the
  delivery of what waits, at start, on resume and when the connection
  returns; and the native crash reports of earlier runs with `nativeCrashes`.
  It never fails on the platform: a plugin that throws or does not answer
  within `platformReadTimeout` is done without, and `platformReadFailures`
  says which (`PlatformReadFailure`). A host whose breadcrumbs say more
  passes its own subclass of `NoticebirdBlocObserver` as `blocObserver`.
  `close()` puts back what it installed, detaches the client and closes the
  HTTP client the start made (one the host passed as `httpClient` stays
  open); the old client is not to be used after it.
- `NoticebirdFlutter.reportZoneError`, the handler of a host's own guarded
  zone.
- `NoticebirdBlocObserver` (in `noticebird` 0.3.0
  `ProtocolNoticebirdBlocObserver`): breadcrumbs of bloc events and changes,
  a bloc's errors captured as handled, and the live blocs per type for a
  feedback report's `blocs` diagnostics group. A bloc that implements
  `UntracedBloc` leaves no breadcrumbs. `BlocErrorReport` and
  `captureBlocError` move here from `noticebird`.
- `NoticebirdNavigatorObserver`: navigation as breadcrumbs, each route named
  by the host's `describe`, its `settings.name` when that is a template by
  `NoticebirdClient.isRouteTemplate` (a rule of shape: no query or fragment,
  no id-like segment; a path of words passes, so an app that pushes such names
  gives a `describe`), or its kind. With `tracksRouteTemplate: true` it keeps
  the client's route template on the topmost page (past dialogs and
  sheets): its template, or none.
- `package:noticebird_flutter/feedback.dart` re-exports the feedback types of
  `noticebird`.
