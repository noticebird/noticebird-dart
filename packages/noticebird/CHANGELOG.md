## 0.11.0

Moves with `noticebird_protocol` 0.11.0: crash events are of schema 8. An
app on 0.11.0 needs a platform that reads schema 8; an older one refuses its
events as an unsupported schema version. The hosted platform reads it
before 0.11.0 is meant for release use.

- `NoticebirdConfig.appPackages`: the Dart packages that are the app's own code. The
  event of a Dart error names them, so a report points at the first line of the
  app's own code. A wrong name throws in a debug build and is left out in a
  release build.
- More frames of a trace are kept: closures and constructors
  (`AuthBloc._onLogin.<anonymous closure>`, `new Session`), and frames for which
  the Dart VM gives no line number (`Session.open (package:app/session.dart)`).
  Until now they were left out, and with them often the place that failed. They do
  not count for the deduplication, and a trace that holds many of them can go past
  its 50 frames for the eight that do.
- Setters and operators (`Cart.total=`, `Cart.[]=`) in a trace that
  `package:stack_trace` wrote are kept too, and in any trace a setter named after a
  credential or a health value, written `AuthBloc.token_=`. These do count: an
  error with one among its first frames can become a new issue. That is rare.
- An event over 64 KiB, which was dropped, goes without its `diagnostics` when that
  is enough, else without its `extra`, else without both. Its diagnostics say what
  went: `noticebird.diagnostics_dropped` and `noticebird.extra_dropped`. The
  event of an app without `crashDiagnostics` can hold that note, and nothing else
  there.
- A native crash carries the trail of its whole run: a step an earlier sent
  event carried stays in it. Until now every sent event emptied the trail the
  collector kept, so a crash after a handled error arrived without the steps
  before it.
- In that trail the last two steps of each of the ten actions seen last come
  before older steps, within 10 KiB: one action that repeats without end no
  longer pushes out the last known state of the others.
- A native crash says when its run last showed a sign of life
  (`lastAliveAt`), that the time of an iOS report is an estimate
  (`occurredAtEstimated`: MetricKit dates it by the start of the period it
  covers), and what the report said of the reason the process was ended
  (`termination`). A value the protocol refuses is left out, and so is a
  termination's namespace that reads as personal data; neither costs the
  report.
- The process id of a native report decides its run. Until now an iOS report
  whose period began before the crashed run went to the run before it, with
  that run's route and trail. A run with another process id is no longer taken
  for the crashed one: without a match the report goes without a route and a
  trail.
- A native report that names a run no longer kept is not taken for another
  run's: it goes with the app and platform of its build alone, or not at all
  when that build is not known.
- A report that borrows its app and platform from another run of the same build
  no longer carries that run's foreground state.
- Of several engines that delivered in one run, the one that wrote last speaks
  for it: after a `close()` and a new start in one process, a crash goes to the
  new start's session, route and trail, once that start delivers. A hang that only the SDK's watch
  reported goes to the start it happened in; the time iOS gives for one is too
  rough for that.
- `NoticebirdClient.close()` stops the native capture for this client: no hang
  is watched for after it. A crash after it is still reported by a later start,
  with the route and trail as they were at the close.
- A native crash says that its run ended in a hang, when that began and how
  long it had lasted (`mainThreadHang`).
- A hang or a disk write delivered during the run it happened in goes to that
  run, by its process id or run id, with its route and trail. Until now it went
  to an earlier run or was dropped.
- `NoticebirdConfig.crashDiagnostics` (off by default): a crash event carries the
  groups of `FeedbackConfig.contextDiagnostics`, sanitised as a feedback report's
  and within 4 KiB: of a Dart error as they are when it is captured, of a native
  crash as its run last had them. The callback is then also asked inside the
  `captureException` of each event that goes, and, with a native capture, each time
  the run state is written, at most twice a second and at a change between
  foreground and background. An error that work it leaves behind does not catch is
  then reported by the client, without groups, and does not reach the app's own
  handler. Never under `regulatedStrict`, and not for the runs before it either
  once it is turned off.
- For an own `NativeCrashCollector`: `NativeCrashRecord.termination` and
  `mainThreadHang`, `NativeRecordedRun.aliveAt`,
  `NativeEngineRecord.startedAt` and `updatedAt`, `NativeRunState.diagnostics` and
  `NativeEngineRecord.diagnostics` are new and optional, and
  `NativeRecordedRun.lastAliveAt` answers the run's last sign of life.
- Breaking for an own `NativeCrashCollector`: `update` takes a function that
  answers the `NativeRunState`, which the collector calls when it writes. The
  trail is no longer made anew for every breadcrumb.
- Breaking for an own `NativeCrashCollector`: `stop` is new and required.
  `close()` calls it once: stop keeping the run and what the collector does by
  itself for this engine, and delete nothing.
- Breaking for a host that checks diagnostics itself: `FeedbackDiagnostics` is
  `DiagnosticGroups` (see `noticebird_protocol` 0.11.0).
- Breaking for a host with a `switch` over `NativeReportSource`: it needs a case
  for `hangWatch`, the SDK's own watch of the main thread.
- `BreadcrumbNames.typeName` gives a name the client's redaction leaves
  alone: a type that ends in a credential word gets a `_` (`RefreshToken` →
  `RefreshToken_`) and a run of ten or more digits is cut to nine. Until now
  such a name cost the step its action, its detail or a part of its message.
  A name that starts with `$` starts at its first letter (`$ProfileState` →
  `ProfileState`), where it was `_ProfileState`, which no detail takes.
- Prose about a credential stays readable: `APNS token has not been received`
  and `invalid token for user` are sent as written, where the credential word
  and the word after it became `[REDACTED]`. After a credential word, or a
  word that leads to its value (`is`, `value`, `Basic`), only a word of a
  closed list of plain words (English, and some Dutch) stays; any other goes,
  whatever it looks like.
- More credentials go: one that prose puts further on (`token is abc123`,
  `password for bob is hunter2`), one after the name of a way to authorize
  (`Authorization: Bearer abc`, of which only `Bearer` went), one in quotes with
  its spaces, one under a key in quotes (`{"password":"hunter2"}`) and one after
  `API key` as two words. Of `token abc123` the word `token` is kept. The
  login in a URL goes too (`postgres://user:password@host`), and so does what
  follows `Incorrect API key provided:`, the second credential of `Invalid
  token: password is hunter2` and a whole map under such a key
  (`"password": {"value": "hunter2"}`).
- Names in quotes stay in a message about a credential (`column refresh_token
  of relation "sessions" does not exist`, `API key missing for flavor
  'staging'`): words in quotes go only right after the credential word, where
  something leads to them (`password set to "hunter two"`), or when they look
  like a value.
- A text that ends in a credential word keeps it, with a full stop after it
  (`deleteDeviceToken` → `deleteDeviceToken.`), where it became `[REDACTED]`.
  A breadcrumb's action, category or detail, a dependency's name or code and a
  termination's namespace that end in one are kept as they are, except after
  `bearer`.
- A `groupingKey` part that holds a credential word may read differently than
  before, and then groups into a new issue. An event without a `groupingKey`
  groups as it did, except a native crash with a frame in an image, the app's
  or the system's, whose name ends in a credential word.
- The time redaction takes no longer depends on the shape of a text, and is
  bounded for every value of an event. Until now a long text without spaces
  (Base64, a minified body) took the square of its length: 60,000 characters
  held the app's isolate for some 40 seconds. Of a text longer than twice its
  field's maximum plus 1000 characters only that start is read. What is behind
  it is never sent; where redaction made the start so short that its end shows,
  `[REDACTED]` stands for the rest. So a text that is one unbroken run past
  that length is sent as `[REDACTED]`, where its first characters were, and a
  `groupingKey` part of that shape groups anew.
- Of a stack trace the first 256 KiB are read, and a line over 1000 characters
  is left out. An `extra` whose strings alone pass a whole event's 64 KiB is
  not read further: that event goes without it.

## 0.10.1

Moves with `noticebird_flutter` and `noticebird_native` 0.10.1, whose examples
build on `material_ui`. No change in this package.

## 0.10.0

- A native `memoryKill` that names its signal is a probable low-memory kill
  (`noticebird_native` 0.10.0 reports Android's foreground `SIGKILL` so): its
  event's type is `ProbableLowMemoryKill` and its message `Probably killed
  for memory in the foreground (SIGKILL)`, an issue of its own beside the
  confirmed `LowMemoryKill`.

## 0.9.1

Moves with `noticebird_native` 0.9.1, which builds with the iOS 27 SDK. No
change in this package.

## 0.9.0

Moves with `noticebird_protocol` 0.9.0: crash events are of schema 7. An
app on 0.9.0 needs a platform that reads schema 7; an older one refuses its
events as an unsupported schema version. The hosted platform reads it
before 0.9.0 is meant for release use.

Changes:

- `captureException(..., dependency:)`, and the facade's the same: a
  `CrashDependency` declares that the error is the failure of a service the
  app depends on (`database`, `auth`, `payments`). The platform keeps one
  issue per place in the code and shows the issues whose events name the
  same failed service within minutes as one incident.
- `NoticebirdConfig.dependencyOf(Object error)`: the dependency of an error
  on every channel, as `shouldCapture` is asked; a `dependency` passed to
  `captureException` wins over it.
- A dependency never costs the event: one `CrashDependency.check` refuses
  is left out and the event sent, as if none was passed. A `dependency`
  passed to `captureException` throws an `ArgumentError` in a debug build
  instead; a `dependencyOf` that throws or answers an invalid one gives
  none. One whose name or code a redaction pattern matches (a digit run of
  ten or more, a UUID, an IPv4 address, a name ending in a credential word)
  is left out whole. The dependency is no part of the client's
  deduplication, and a queued event keeps it.
- `NoticebirdRecorder(dependencyOf:)`, asked as the app's client asks it.

## 0.8.0

Moves with `noticebird_protocol` 0.8.0: a breadcrumb is a message first,
with optional details; crash events are of schema 6, feedback reports of
schema 3.

Breaking changes:

- `NoticebirdClient.addBreadcrumb(String message, {action, category, level,
  details, at})`, and the facade's the same: the message is all a step
  needs (`addBreadcrumb('List opened', category: 'ui')`); `details` are
  extra lines under the step, each `name: value`. `recentBreadcrumbs`
  holds the steps as recorded, each message bounded at
  `NoticebirdClient.maxBufferedMessageLength` (1000), which replaces
  `maxBufferedTagValueLength`.
- An event or a report carries a step sanitized per entry: a line break or
  a control, invisible or bidirectional character in the message becomes a
  space, and the message is redacted and cut to 200 characters (a cut never
  splits a surrogate pair; an unpaired surrogate in a sanitized text
  becomes U+FFFD); an action, a category, or a detail the protocol does not
  take, or that reads as a credential, a health value or an identifier
  (its name on its own, or `name: value` read together), is left out, and
  the step kept; under `regulatedStrict` every detail string is left out.
  A step over 512 bytes loses its last details first, then the end of its
  message; a trail over its budget loses its oldest steps. What went is
  counted — a cut message as one value, the steps a feedback report leaves
  out to fit 64 KiB too: an event's `breadcrumbDrops` (`detailsDropped`,
  `stepsDropped`), a report's `noticebird.dropped_values`.
- `NativeRunState.breadcrumbDrops` and `NativeEngineRecord.breadcrumbDrops`:
  what a run left out of its trail reaches its native crash's
  `breadcrumbDrops`.

Changes:

- `NoticebirdConfig.beforeBreadcrumb`: the app's own look at every
  breadcrumb, by hand or from an integration, before the client keeps it;
  it answers the step, changed or as it is, or `null` to leave it out (not
  counted: the app's choice); one that throws leaves the step out.
- `BreadcrumbNames.typeName` names a type as a breadcrumb does (no type
  arguments or leading underscores, a freezed `_$…Impl` reduced to its
  case, a character outside `[A-Za-z0-9_]` a `_`), for an observer an app
  writes.
- `FeedbackConfig.contextDiagnostics` is the app's own hook; the SDK fills
  no group itself.
- An event kept offline by 0.7.0 (schema 5) and a feedback report kept by
  0.7.0 (schema 2) are still sent as they were written.

## 0.7.0

Moves with `noticebird_protocol` 0.7.0: feedback reports are of schema 2.
The crash event's schema (5) is unchanged.

Breaking changes:

- Verified reporters are gone: a report's reporter is who the app says its
  user is (`setUser`, `setUserId`), as the app gives it. Removed with them:
  - `FeedbackConfig.reporterAssertion` and `FeedbackConfig.requireVerified`;
    `FeedbackConfig`'s constructor is `const` and no longer throws;
  - `FeedbackDelivered.verified`, `FeedbackAccepted.verified` and
    `FeedbackRejection.unverified`;
  - `FeedbackAssertionRefused`: a `FeedbackTransport` of the host's own no
    longer answers it, and `FeedbackHttpTransport` no longer reads a `401
    invalid_reporter_assertion` or the submit answer's `verified`.
- The removals of `noticebird_protocol` 0.7.0, which this package exports:
  `FeedbackReport.reporterAssertion` and its limits and pattern.
- `PendingFeedback.toJson` writes format 2, and `PendingFeedback.fromJson`
  refuses any other. A report that a client before 0.7.0 kept offline, of
  feedback schema 1, which the platform refuses, is no pending report:
  `FileFeedbackOfflineStore` deletes it on the device rather than send it,
  and a store of the host's own forgets what `fromJson` refuses
  (`FeedbackOfflineStore.pending`). It is not told to
  `FeedbackConfig.onSettled`.

Changes:

- The consumer docs (this README, `docs/integration.md`, the `noticebird`
  skill and its privacy and limits reference) drop the section on verified
  reporters, and say that a report's `user` and `userContext` are as the
  app gives them: nothing checks them.

## 0.6.0

Moves with `noticebird_protocol` 0.6.0.

Breaking changes:

- The removals of `noticebird_protocol` 0.6.0, which this package exports:
  `CrashEvent.maxTags`, `TypedBreadcrumb.maxDataTags`, `CrashEvent.userId`
  (with the `userId` parameter of `CrashEvent`'s constructor) and
  `CrashEvent.userIdPattern`, and the rule that an event never carries both
  `user` and `userId`. The client never set a `userId`; `setUserId` still
  sets the id of the event's `user`.

Changes:

- The feedback report's conformance kit leaves, through
  `noticebird_protocol` 0.6.0.
- The `json_schema` dev dependency is dropped: no test validates against
  the kit's schema any more.
- The consumer docs (this README, `docs/integration.md`, the `noticebird`
  skill and its privacy and limits reference) describe what an integrator
  needs: every limit an app's own input or config can hit, what each
  outcome means and the `CrashTransport.send` contract of a custom
  transport. They no longer describe how the platform groups, redacts or
  refuses on its side, the wire format's internals, or limits an app cannot
  hit; they now say that a refused breadcrumb is left out alone, that a
  host's invalid feedback input is `FeedbackRejected` with its `path`, and
  that the platform refuses an invalid crash event.
- `NoticebirdRecorder`'s doc says what it records: each event built,
  sanitized and encoded by the real client, as in the app, and not what the
  platform would accept.
- The consumer docs list what a host's backend must mint as a reporter
  assertion: only the header fields `alg` (`EdDSA`), `kid` and `typ`
  (`JWT`), only the claims `sub`, `aud`, `iat`, `exp`, `email`, `name` and
  `role`, the role's pattern, the e-mail and name rules, at most 24 hours
  from `iat` to `exp`, and `iat` at most 5 minutes ahead of the platform's
  clock. An assertion with any other claim (`iss`, `jti`, `nbf`) leaves
  every report unverified.
- `setUserId`'s doc and the consumer docs say that stripping an id to
  `[A-Za-z0-9_-]` and cutting it to 100 characters is this client's own
  stable normalisation, not a rule of the protocol. It is unchanged, so an
  account keeps the id its earlier reports were stored under.

Fixes:

- A capture tag the protocol refuses, a NaN or an infinite number, is left
  out of the event alone (`isTagValue`), as a breadcrumb's data or an
  `extra` value is. Before, it dropped the whole event (`dropped`).
- A breadcrumb the protocol refuses, such as one whose action is outside
  `TypedBreadcrumb.actionPattern` (`Route.Push`) or longer than
  `TypedBreadcrumb.maxActionLength`, or whose data holds a NaN or infinite
  number, is left out of a crash event alone, as a feedback report's trail
  leaves it out. Before, it dropped the whole event (`dropped`). A native
  crash event leaves it out the same way, and so does the run state handed
  to a `NativeCrashCollector`.

## 0.5.0

Breaking changes:

- `CrashHttpTransport` takes the API's base, `apiUrl`, in place of the
  envelope URL `endpoint`, and adds its routes itself: crash events go to
  `<apiUrl>/v1/envelope`, feedback to the feedback routes below the same
  base, a proxy's path prefix kept. `apiUrl` is required: the SDK no longer
  sends to the hosted API by default. `hostedEndpoint` is now
  `hostedApiUrl` (`https://api.noticebird.com`). An `apiUrl` that is no
  `http` or `https` URL with a host, has a query, a fragment or credentials,
  or ends in a route (`/v1`, `/v1/envelope`, `/v1/feedback`) throws an
  `ArgumentError`. Migrate
  `CrashHttpTransport(endpoint: Uri.parse('https://api.example.com/v1/envelope'), …)`
  to `CrashHttpTransport(apiUrl: Uri.parse('https://api.example.com'), …)`,
  and a transport that relied on the default to
  `apiUrl: CrashHttpTransport.hostedApiUrl`.
- `FeedbackHttpTransport.of` no longer throws: the crash transport checks
  the API URL.

Changes:

- `captureException` asks the capture filter before it keeps the capture:
  a capture `NoticebirdConfig.shouldCapture` ignored no longer replaces the
  error's earlier one, so `eventIdOf` keeps answering the id of the event
  the host's own report point made for an error it rethrew.
- `NoticebirdClient.reportedContext` and `Noticebird.reportedContext`
  (`ReportedContext`): the app, the platform and the locale as a report
  carries them, for a feedback form that shows what goes out. The locale is
  the one a feedback report sent now carries: none under `regulatedStrict`
  and none the protocol refuses.
- `package:noticebird/testing.dart`: `NoticebirdRecorder`, a real client
  whose events are recorded instead of sent, without a network and without
  deduplication (`events`, `eventOf(error)`, `attach()`, `close()`), on a
  `RecordingCrashTransport`.

## 0.4.0

`noticebird` is pure Dart now: it no longer depends on the Flutter SDK or on
`bloc`. A Flutter app starts it with `NoticebirdFlutter.start` of the new
package `noticebird_flutter`, which installs what this package installed
before and wires the rest.

Breaking changes:

- `run()`, `installGlobalHandlers()`, `uninstallGlobalHandlers()` and
  `handlersInstalled` are removed. Migrate to `NoticebirdFlutter.start`,
  which installs the handlers; a host with a zone of its own passes
  `NoticebirdFlutter.reportZoneError` as its handler.
- `ProtocolNoticebirdBlocObserver` is removed. Migrate to
  `NoticebirdBlocObserver` of `noticebird_flutter`, which the start sets as
  `Bloc.observer`; `BlocErrorReport` and `captureBlocError` move there too.
- `FeedbackScreenshot` is removed: `captureFeedback`'s `screenshot` is the
  picture's bytes (`Uint8List`), PNG, JPEG or WebP by their signature.
  Bytes of another type, or more than 5 MiB, are left out and the report says
  so, instead of rejecting it. Migrate by passing the bytes.
- `feedbackDeliveries` is removed, on the client and the facade. Migrate to
  `FeedbackConfig.onSettled`, a callback told the end of each kept report.
- `CrashOfflineStore.readAndClear` is now `read`, which keeps what it read:
  the client writes the queue back right after each read, and calls one
  method of the store at a time. Migrate by no longer clearing in the read.
- `DiscardingCrashTransport` is removed: `NoticebirdClient`'s `transport` is
  optional, and a client without one uploads no crash events. Migrate by
  passing no transport.
- `CaptureOutcome.discarded`, a new value: a capture of a client without a
  transport makes no event and has no event id. Migrate an exhaustive
  `switch` by adding the case.
- `FeedbackConfig.transport` is optional: a config without one sends no
  feedback (`FeedbackDisabled`), and the rest of it is checked all the same.
- `captureFeedback` takes no `diagnostics` any more: the host's diagnostics
  go into the moment, `feedbackMoment(diagnostics:)`, taken when the sheet
  opens. Migrate by moving the argument to `feedbackMoment`.
- `Noticebird.captureFeedback` answers `FeedbackDisabled` without an attached
  client, instead of `null`: its type is `Future<FeedbackOutcome>`.
- A feedback report's `diagnostics` are sanitised instead of refused: a key
  that is no key, a value the report does not take, a group or value past
  the limits is left out and counted, and the report is sent. The client
  notes what it left out in a diagnostics group of its own, `noticebird`
  (`dropped_values`, `screenshot_dropped`, and `moment_taken_at` for a moment
  passed in and taken before the capture); a host's group of that name is
  left out. An enum is sent as its name, a `DateTime`
  in UTC. Migrate by dropping code that guarded against `invalidInput` on
  diagnostics.
- `setRouteTemplate` refuses a template with a query or a fragment
  (`/lists/:listId?tab=1`) as a raw route: it throws in a debug build and is
  dropped in a release build. Migrate by passing the template alone.
- Without a transport, a `flush()` keeps the stored event queue for a later
  run that uploads, and `reportNativeCrashes()` claims no native report.

New:

- `NoticebirdClient.feedbackMoment()` (and `Noticebird.feedbackMoment()`)
  takes what a feedback report is about when the feedback sheet opens: the
  route template, the context diagnostics, the host's own `diagnostics` and
  when; `captureFeedback(moment:)` sends it. Without a moment it is taken at
  the capture, with the context diagnostics only. `FeedbackMoment` holds it
  (`contextDiagnostics`, `diagnostics`). Its route is checked where the
  report is built, by `isRouteTemplate`, and redacted as `setRouteTemplate`'s
  is: a raw route throws in a debug build and is left out in a release
  build.
- `FeedbackConfig.contextDiagnostics`: diagnostics groups a framework
  integration takes with each moment, before the host's own.
- `NoticebirdConfig.locale`: the app's locale for each feedback report.
- `NoticebirdClient.eventIdOf(error)`: the id of the event the last capture
  of an error made, once that capture settled, for a feedback report's
  `relatedEventId`.
- `NoticebirdClient.close()` stops what the client does by itself: the
  drain of kept feedback, and the delivery of native reports that arrive
  later.
- `NoticebirdClient.isRouteTemplate(route)`, the rule `setRouteTemplate`
  holds a route to.
- `FileCrashOfflineStore(directory)`: the crash events' offline queue as one
  file, written to a temporary file and renamed, unencrypted.
- The reporter assertion is held per user (`setUser` / `setUserId`) until
  5 minutes before its `exp`, and reports captured at once share one
  provider call; another user, `null` or a refusal by the platform asks
  again. Without a user it is asked for every report.
- A `flush()` asked while one runs runs again after it, instead of skipping;
  a kept feedback report is drained by the client when it is due, so a
  `Retry-After` while online does not wait for the next flush.
- The client writes its crash store one write at a time, each writing the
  queue as it is when it runs.
- Platform detection uses `dart:io`, with a branch for the web; a debug
  build is a build that runs asserts.

## 0.3.0

Breaking changes:

- `captureException`, `captureBlocError` and `reportNativeCrashes` return a
  `CaptureResult` instead of a bare `CaptureOutcome`, on the client and on
  the `Noticebird` facade. Its `outcome` is the unchanged `CaptureOutcome`,
  and its `eventId` the id of the event that stands for the error (this one
  when sent or queued, the earlier one when deduplicated, `null` when nothing
  went), to name the crash a feedback report is about. Migrate by reading
  `.outcome`: `switch ((await client.captureException(e, s)).outcome) { … }`.
- `captureUserReport` is removed, from the client and the `Noticebird`
  facade: send a user's report with `captureFeedback`, which sends a feedback
  report instead of an event.
- `FeedbackHttpTransport` is made from the app's crash transport,
  `FeedbackHttpTransport.of(crashTransport)`, which shares its endpoint,
  publishable key and HTTP client, so they are configured once. Its
  constructor and its `close()` are removed (the HTTP client is the crash
  transport's to close), and so are `requestTimeout`, `uploadTimeout` and
  `defaultRetryAfter`.
- A `FeedbackDelivery` carries only what the client acts on:
  `FeedbackAccepted.replay` and `reportId`, `FeedbackUploadSlot.expiresAt`,
  `FeedbackFinalRefusal.status`, `FeedbackAssertionRefused.reason` and
  `FeedbackTransient.status` are removed.
- `CrashHttpTransport.publishableKeyPattern` is removed.
- `CrashTransport.send` takes the event as the client wrote it, its
  canonical JSON (`String eventJson`), instead of the `CrashEvent`: the
  client checks and writes an event once, and a `flush()` sends a stored
  event as the same text, reading back only its id. A fake transport that
  asserts on what it was sent decodes the JSON. A custom transport that
  posts the event itself posts the given JSON unchanged as the body, and
  never re-encodes it.
- An offline store's entry without an event id is discarded at a `flush()`;
  any other entry is sent as it is stored.
- An event the platform refuses for good — a `CrashTransportException`
  with the new `refusedForGood`, see `CrashTransport.send` — is dropped
  instead of queued: at the capture it is `dropped`, and a `flush()`
  removes it and goes on with the next event instead of stopping at it for
  good.
- Takes `noticebird_protocol` 0.3.0, which builds crash events and feedback
  reports and no longer reads them: `CrashEvent.fromJson`,
  `crashFingerprint`, `privacyViolation` and the value types' `fromJson`
  are removed from what `noticebird.dart` exports, and the value types
  have a `check()` instead; its feedback library's
  `FeedbackDiagnostics.build` refuses a value with a `ProtocolException`
  (see its CHANGELOG).

New:

- User feedback: `NoticebirdClient.captureFeedback` (and
  `Noticebird.captureFeedback`) sends a user's report — a bug, an idea,
  anything else — with an optional screenshot, contact address,
  diagnostics, user context and related event id, and answers a sealed
  `FeedbackOutcome`: `FeedbackDelivered` (with the ticket to show the
  reporter, and whether the reporter was verified), `FeedbackQueued`,
  `FeedbackDisabled` or `FeedbackRejected` with a `FeedbackRejection` and,
  where one is at fault, the JSON path of the value. It never throws: a
  value the host passed that the report refuses throws an `ArgumentError`
  in a debug build only. The client fills in the app, platform, locale,
  session, route template, user and the breadcrumb trail; the message is
  redacted on the device like an event's; the user context is checked for
  its shape and sent as given, for the platform to redact; under
  `regulatedStrict` no user, user context or locale is sent.
  - `NoticebirdConfig.feedback` takes a `FeedbackConfig`: its `transport`
    (`FeedbackHttpTransport.of(crashTransport)` for the hosted API), an
    optional `reporterAssertion` provider, called once per report when it is
    captured, given 5 seconds, and not asked again when the platform
    refuses its assertion; `requireVerified`, which rejects an unverified
    report instead of sending it; and an optional `offlineStore`.
  - `FeedbackScreenshot` carries the screenshot's bytes and type (PNG, JPEG
    or WebP, at most 5 MiB), checked before any request.
    `FeedbackContact.isValid` checks a contact address the way a report
    does, so a form can check it first.
  - A report whose screenshot slot answers `report_conflict` is submitted:
    a replay delivers it with its ticket, and `report_conflict` again, its
    own earlier delivery the platform can no longer compare once retention
    deleted the screenshot, delivers it without one.
- The feedback offline queue: a report that does not get through is kept
  in `FeedbackConfig.offlineStore`, answered `FeedbackQueued`, and sent
  again by `flush()`, with the platform's `Retry-After` or a backoff from
  30 seconds to 6 hours that survives a restart.
  - `FeedbackOfflineStore` is the interface, of `PendingFeedback` entries
    in a stable JSON form, the screenshot kept apart.
    `FileFeedbackOfflineStore(directory)` keeps them as files, unencrypted;
    on the web its calls throw, so a report that does not get through there
    is `FeedbackRejection.noStore`. Under `regulatedStrict` the store must
    be encrypted.
  - The client keeps at most 10 reports and 20 MiB, the oldest evicted
    first (`FeedbackRejection.evicted`), and removes a report 7 days old
    (`FeedbackRejection.expired`).
  - `NoticebirdClient.feedbackDeliveries` streams a `FeedbackSettled` for
    each kept report when it is delivered or rejected for good, and
    `pendingFeedbackCount` says how many wait.
- All feedback types — the ones above, the transport and the report's model
  — are in `package:noticebird/feedback.dart`; the main library exports
  none of them, so they cannot clash with an app's own feedback classes.
- `run()` calls `flush()` once at start, so the events and feedback an
  earlier run queued go out. `flush()` writes the merged event queue back
  to the offline store before it sends, so a process that dies during the
  send keeps the stored events; a second `flush()` while one runs skips
  only what that one is still sending, instead of returning at once.

## 0.2.0

- Takes `noticebird_protocol` 0.2.0, which adds the feedback report v1 model
  in `package:noticebird_protocol/feedback.dart`.
- The feedback transport, in a library of its own,
  `package:noticebird/feedback.dart` (the main library is unchanged, so its
  names cannot clash with an app's own feedback classes):
  `FeedbackTransport` and `FeedbackHttpTransport`, which request a screenshot
  slot, upload the bytes and submit a report, and turn every answer into one
  `FeedbackDelivery`. The upload URL is resolved against the slot request's
  URL, so a proxy's path prefix survives, and the publishable key goes only
  to the API's own origin. Capturing feedback from the app follows in a later
  release.
- `CrashHttpTransport` refuses a key that is not publishable before it opens
  an HTTP client.

## 0.1.0

First public release.
