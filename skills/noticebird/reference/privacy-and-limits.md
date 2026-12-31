# Privacy rules and limits

Every limit here is one an app's own input or config can hit. The client repairs what
it can: a value it can shorten is shortened, a value it can do without is left out and
the rest still goes. What it cannot repair is said per row.

The platform checks every crash event and every feedback report again when they arrive,
and refuses one that is invalid. The client writes each by the protocol's rules, so the
limits below are the ones to keep to.

## Configuration ranges

`NoticebirdConfig` throws `ArgumentError` at construction when a value is out of range,
and so does `NoticebirdFlutter.start`, which passes its `breadcrumbBuffer` (default 100,
the trail of a feedback report) and keeps the other defaults.

| Setting | Default | Allowed |
|---|---|---|
| `maxPendingEvents` | 50 | 0–200 (`0` disables the queue: a failed send becomes `dropped`) |
| `maxBreadcrumbs` | 50 | 0–50 (per event) |
| `breadcrumbBuffer` | `maxBreadcrumbs` | `maxBreadcrumbs`–200 (kept in memory for `recentBreadcrumbs`) |
| `maxDeduplicationEntries` | 100 | 1–1000 |
| `deduplicationWindow` | 1 minute | any non-negative `Duration`; at zero nothing is a repeat, and with `crashDiagnostics` a callback that leaves failing work behind is asked again for each of its errors, without end |

## Crash events

| Value | Limit | When it breaks the limit |
|---|---|---|
| `AppMetadata` `name` / `version` / `build` / `release` | 1–100 / 1–50 / 1–50 / 1–160 characters | `NoticebirdConfig` and the start throw `ArgumentError`; the start reports `unknown` for a version or build the platform gives that the protocol refuses |
| `PlatformMetadata` `osVersion` / `deviceClass` | 1–100 / 1–100 characters | `NoticebirdConfig` throws `ArgumentError` |
| `sessionIdFactory`'s id | `^[A-Za-z0-9_-]{16,64}$` | every event is `dropped`, every feedback report `FeedbackRejected(failed)` |
| `appPackages` | at most 16 names, each `^[A-Za-z_][A-Za-z0-9_.]{0,63}$` and matched by no redaction pattern | the name, or the seventeenth, throws in a debug build; left out in release. None left is not declared |
| `eventIdFactory`'s id (`NoticebirdClient`) | `^[0-9a-fA-F-]{36}$`; a UUID in the 8-4-4-4-12 shape (such as a UUIDv7) also serves as a feedback report's `relatedEventId` | every event is `dropped` |
| route template (`setRouteTemplate`, `feedbackMoment(routeTemplate:)`) | starts with `/`, at most 200 characters, and passes `NoticebirdClient.isRouteTemplate`: no query or fragment, no id-like segment | throws in a debug build; left out in release |
| `setUser` (`CrashUser`) | at least one field; `id` / `email` / `name` / `ipAddress` 1–100 / 1–254 / 1–200 / 1–45 characters | the user is left out |
| `setUserId` | — | the client's own stable form of the id, not a protocol rule: characters outside `[A-Za-z0-9_-]` are stripped, the rest cut to 100 |
| `tags` | `AllowedTag` keys; a string, a finite number or a boolean | strings are redacted and cut to 100 characters (ellipsis included); a NaN or infinite number leaves the tag out alone |
| breadcrumb `message` | one line of 1–200 characters, no control character, at most 512 bytes for the whole step | line breaks and control characters become spaces; redacted, then cut to 200 characters and, past 512 bytes, further; a cut counts as one dropped value |
| breadcrumb `action` / `category` | `^[a-z][A-Za-z0-9_.-]*$`, at most 100 / `^[a-z][a-z0-9_]*$`, at most 32 | left out alone, and counted; the step is kept |
| breadcrumb `details` | at most 16 entries; names `^[a-z][A-Za-z0-9_]*(\.[a-z][A-Za-z0-9_]*)*$`, at most 48; a finite number of at most 2^53, a boolean or a string of at most 64 `[A-Za-z0-9_.:/+-]` | an entry whose name or value the protocol refuses, whose name names a credential, health measure or identity, or that reads as one together with its value (`name: value`), is left out alone and counted; under `regulatedStrict` every string |
| `groupingKey` | at most 8 parts of at most 100 characters | each part redacted and cut, empty parts left out, the first 8 kept; none left is no key |
| `dependency` (`CrashDependency`) | `name` `^[a-z][a-z0-9_.-]{0,47}$`, a service's name and nothing else; `code` `^[A-Za-z0-9]{1,8}$` | an explicit one throws in a debug build; otherwise the dependency is left out and the event sent. One whose name or code a redaction pattern matches (a digit run of ten or more, a UUID, an IPv4 address, a name ending in `bearer`) is left out too |
| `extra` | below | left out or cut, silently |
| the whole event | 65,536 bytes (64 KiB) of canonical JSON | the event goes without its `diagnostics` when that is enough, else without its `extra`, else without both, and the note group `noticebird` says so (`diagnostics_dropped`, `extra_dropped`, each `too_large`), also without `crashDiagnostics`; still over, it is `dropped` |
| `diagnostics` (`crashDiagnostics`) | a report's groups, keys and values (below), 4 KiB (4,096 bytes) encoded | a group or value that breaks a rule is left out, the last groups go until the whole fits; `noticebird.dropped_values` counts both |

A breadcrumb that is left out costs only itself: before 0.6.0 one bad action
(`Route.Push`) dropped the whole crash event.

### `extra`

`extra` is for small technical context. The client applies these rules before the event
is built, and never drops the event over them:

- at most 20 keys, each `^[A-Za-z][A-Za-z0-9_.-]{0,63}$`; a key that breaks it is left out;
- a value is a string (redacted, cut to 1000 characters), a finite number, a boolean,
  `null`, a list or a map; lists and maps hold at most 20 entries and nest at most two
  levels; any other value, a NaN or infinite number, and anything deeper is left out;
- a key is left out when the protocol's `PrivacyPatterns.extraKeyViolation` names it — it
  is exactly `name` after normalization, or its normalized form contains a credential word,
  a health measure or an identity — or when it contains `fitbit`, `google` or `patient`.
  Normalization lowercases and removes everything outside `a-z0-9`, so `User_ID`,
  `user-id` and `userId` are all caught. The lists live in the protocol (`privacy.dart`).

## Redaction

Applied by the client to messages, breadcrumb messages, the route template, tag strings,
grouping key parts, `extra` string values and native image names in **every** privacy
profile, when an event is built (the breadcrumb buffer behind `recentBreadcrumbs` keeps
the values as recorded). Each match becomes `[REDACTED]`; a breadcrumb detail is not
redacted but left out, when its entry read as `name: value` holds a match:

- email addresses
- JWTs (`eyJ…`.`…`.`…`)
- credentials, by the words `bearer`, `token`, `secret`, `password`, `api_key` and
  `authorization` (below)
- UUID-shaped hex runs, phone-number-like digit runs, IPv4 addresses
- `glucose`, `ecg`, `electrocardiogram`, `heart rate`, `blood pressure`, `spo2`,
  `diagnosis`, `observation` followed by `:` or `=`

Prose about a credential stays, the credential goes:

| Text | Sent |
|---|---|
| `the token has expired`, `invalid token for user` | as written |
| `token abc123`, `the password hunter`, `password is hunter` | `token [REDACTED]`, `the password [REDACTED]`, `password is [REDACTED]` |
| `password for bob is hunter2` | `password for bob is [REDACTED]` |
| `password set to "hunter two"` | `password set to [REDACTED]` |
| `column refresh_token of relation "sessions"` | as written |
| `Invalid token: password is hunter2` | `Invalid [REDACTED] password is [REDACTED]` |
| `token: abc`, `Bearer abc`, `Authorization: Basic abc` | `[REDACTED]`, the word included |
| `op:deleteDeviceToken` (a credential word ends the text) | `op:deleteDeviceToken.` |

Right after a credential word, or a word that leads to its value (`is`, `value`, `Basic`),
only a word of a closed list of plain words (English, and some Dutch) stays, so a word the
list does not know goes there even when it is prose. Further on in the clause a word goes
when it looks like a value: six or more characters that mix letters and digits, the padding
of Base64 (`==`), or, after `is` or `was`, anything not plainly written. Words in quotes are
often a name there (`API key missing for flavor 'staging'`) and stay, unless one looks like a
value or something leads to them: `is`, `set to`, `changed from … to`, `provided`, `given as`,
`for bob:`. Kept there are a source location, a URL, the path of a versioned API
(`/v1/session`), a time of day, a 32-bit error code (`0x80090030`), an Apple device model
(`iPhone15,2`) and names such as
`HTTP/1.1` and `OAuth2Exception`. The login of a URL goes: `https://[REDACTED]@host`.

What this lets through:

- a password that is itself a word of the list (`password is expired`);
- an all-letter password further on in the clause (`password for bob is hunter`), or one in
  quotes that nothing leads to (`password refused, "hunter two"`), where a name is as
  likely: `password saved as "hunter two"`, `password of bob: "hunter two"`,
  `new token issued: "abcdefghij"`;
- of a value of several words without quotes all but the first
  (`{password: hunter two}`), under a key in quotes the first too
  (`{"password": hunter two}`), and of a list all but its first word
  (`"password": ["hunter two", "x"]`);
- what follows a key without a value on the same line, when prose about another
  credential comes between (`token: token for bob is "hunter two"`);
- a credential under a word that is not one of the six above (`passwd`, `cookie`,
  `private_key`), unless it has a form of its own.

A text that ends in a credential word gets a full stop after it, which keeps the next value
of the event from reading as the credential. So a route or a tag that ends in one carries it
too: the route `/settings/password` is sent as `/settings/password.`.

Redaction reads the start of a long text only: twice the field's maximum plus 1000
characters (2024 for a message, 1200 for a tag). Where redacting made that start so short
that its end shows, `[REDACTED]` stands for all that came after, and for a word or number
the end fell in. A text that is one unbroken run past that length, such as Base64, is sent
as `[REDACTED]`.

The patterns are built from the protocol's `PrivacyPatterns`. A breadcrumb `action` or
`category` that matches one is left out of its step, and counted. The platform checks a
breadcrumb again on arrival, by the same rules and the project's privacy profile, and
also reads an id joined by `_` (`row_<uuid>`) as one; under `regulatedStrict` a crash
event whose breadcrumb message still holds a match is refused, and a feedback report
leaves that step out. A pattern sees only what has a recognizable form: a surname, a
postcode or an unnamed 9-digit number passes it, so keep user content out of a
breadcrumb, or scrub it in `beforeBreadcrumb`. A native image name, whose characters allow no
`[REDACTED]`, has each match replaced by `redacted`. The route template is redacted when
it is set, then cut to its 200 characters.

A function name in a stack frame is respelled rather than redacted, so it keeps its
words: a long digit run is cut, and a name that would read as a secret or an address
changes a separator (`AuthHeader.bearer_`, `AuthBloc.token_=`, `Codec.1_2_3_4`). A native
symbol also loses its compiler hash suffixes (`.__uniq.…`, `.llvm.…`), which change with
every build.

Redaction is a safety net, not a design. Do not rely on it to scrub a value you chose to
pass — pass a safe value instead.

## Stack frames

`exception.stackTrace` keeps the frames of packages only, the first 50, in the VM shape
`#<i> <function> (<location>)`; a trace with none is sent as `<no-app-frames>`:

- a VM frame of a package (`#0 Cubit.load (package:app/cubit.dart:42:7)`), with its own
  number. A closure (`Cubit.load.<anonymous closure>`), a constructor (`new Session`), a
  setter or operator (`Cubit.mode=`, `Cart.[]`) and a frame the VM gives no line for
  (`(package:app/cubit.dart)`) are frames like any other;
- a `package:stack_trace` friendly frame (`package:app/cubit.dart 42:7  Cubit.load`), by the
  same rules;
- a JavaScript frame of a dart2js build — V8's `at cOy.$0 (https://host/main.dart.js:375562:14)`
  (also anonymous, `async` and `new`) or Firefox's and Safari's
  `cOy.$0@https://host/main.dart.js:375562:14` — in a script named `<name>.dart.js` or
  `<name>.dart.js_<n>.part.js` (a deferred part). It keeps the script's file name alone,
  so no host, path or query leaves the device: `#1 cOy.$0 (main.dart.js:375562:14)`.
  Line and column stay, so the build's source map (`flutter build web --source-maps`)
  can lead them back to the Dart source. A function whose name is not identifiers and
  `<anonymous>` joined by dots is written `<anonymous>`.

A frame the redaction patterns still match (a name holding an e-mail address, a file named
like a phone number) is left out. Every other frame — the SDK's, the engine's,
`canvaskit.js`, `flutter.js`, a browser extension's, another origin's library — is left
out too, and so is a line of more than 1,000 characters. Of a trace only the first
256 KiB are read. The client cuts the message and the stack trace to the protocol's
lengths.

`exception.appPackages` holds the packages the app declared as its own code
(`appPackages`), sorted, whether or not the trace names them; without it a report cannot
say which of the frames are the app's.

Without a `groupingKey` an error is known by its type and the first eight `package:` frames
with a line number and a function without a space in its name: a closure, a constructor or a
frame without a line does not count, so an error keeps the group it had before 0.11.0, which
left those frames out. (An error with a setter or an operator among them can have a new
group: some of those were left out too.) To keep these eight, a trace whose first 50 frames
hold fewer goes on past the 50 for them alone.

A web (dart2js) event without `package:` frames is deduplicated by its type alone; to
group such events yourself, pass a `groupingKey` (`SKILL.md`, Capturing).

In a minified dart2js build every type is named `minified:<id>`; a Dart core error
(`StateError`, `ArgumentError`, `IndexError`, `TimeoutException`, …) is sent under its core
type's name instead, and any other type keeps its minified name.

## What `regulatedStrict` changes

| | other profiles | `regulatedStrict` |
|---|---|---|
| `sanitizedMessage` | sanitized `toString()` | exception type only |
| `extra` | sanitized | `{}` |
| `user` | filtered by `CrashPiiConfig` | `null` |
| tag strings | redacted and shortened to 100 chars in an event (ellipsis included) | the same |
| breadcrumb message and details | the message redacted and cut to 200 chars, details per entry (above); `recentBreadcrumbs` keeps a step as recorded, its message up to 1000 | detail strings left out |
| `groupingKey` | each part redacted and cut to 100 chars, empty parts left out, the first 8 kept; none left is no key | the same |
| `dependency` | as declared, when the protocol takes it | the same |
| `diagnostics` of a Dart error | the app's groups with `crashDiagnostics` only; without it at most the client's note of what an event over 64 KiB goes without | not asked for, not sent |
| a native crash's trail and `diagnostics` | the trail; `diagnostics` with `crashDiagnostics` only | neither stored nor sent |
| offline store | any | must report `isEncrypted: true` or the config throws |

## Keys

Clients authenticate with a publishable key, `<prefix>_pk_<token>` (`noticebird_pk_…`;
older `crash_pk_…` keys stay valid); `CrashHttpTransport` checks that shape rather than a
fixed prefix and refuses anything else, a secret `…_sk_…` key included, in its
constructor. It sends the key as `Authorization: Bearer <key>`. The project, environment
and privacy profile come from the key, never from the payload. A secret key in a shipped
client is a security incident, not a configuration mistake.

## Feedback reports (`captureFeedback`)

A report is not an event, and its limits are its own. The message, the contact address,
the user context and the related event id are refused: one that breaks its limit throws
`ArgumentError` in a debug build and is `FeedbackRejected(invalidInput, path)` in release,
`path` naming the value at fault. The screenshot and the diagnostics are sanitised
instead: what breaks a limit is left out, the report is sent, and the client's note group
says what went. A value the client fills in itself and the report refuses (a locale, a
route template, a user field, a trail item) is left out.

| Field | Limit |
|---|---|
| `message` | 1–4000 characters after redaction; U+0000 removed, then redacted as an exception message is and cut to 4000 |
| `contactEmail` | 3–254 characters, `^[^@\s]+@[^@\s]+$`, no U+0000 (`FeedbackContact.isValid`) |
| `userContext` | 1–32 keys `^[A-Za-z][A-Za-z0-9_-]{0,63}$`; a value is a string of 1–256 characters, a finite number, a boolean, an array of 1–16 of those, or an object of 1–32 keys holding those (one nested level, never an object in an array); no U+0000 in a key or a string; at most 8 KiB (8,192 bytes) in compact UTF-8 JSON (`FeedbackUserContext.check`) |
| `relatedEventId` | a UUID of any version in the 8-4-4-4-12 hex shape, such as a `CaptureResult.eventId`; the client lowercases it |
| screenshot | one, PNG, JPEG or WebP by its bytes' file signature, at most 5 MiB (5,242,880 bytes); bytes of another type, or more, are left out (`noticebird.screenshot_dropped`) |
| `diagnostics` | at most 16 groups of at most 32 values, keys `^[a-z][a-zA-Z0-9_]{0,63}$`, at most 16 KiB (16,384 bytes) encoded; a value is a boolean, a finite number, a UTC timestamp, a lowercase UUID v4 or a token of 1–64 characters `[A-Za-z0-9_.:+/-]`; an enum is sent as its name, a `DateTime` in UTC. The context groups (`FeedbackConfig.contextDiagnostics`, `feedbackContextDiagnostics` of the start) come first, then the host's (the moment's `diagnostics`), whose groups of a context group's name are left out; one group's room is kept for the note. A group or value that breaks a rule is left out and counted (`noticebird.dropped_values`), and the last groups go until the whole fits; a value is never shortened |
| the note group `noticebird` | the client's own: `dropped_values` (how many diagnostics values, trail values and trail steps were left out), `screenshot_dropped`, `moment_taken_at` (when a moment passed in was taken, if before the capture); a host's group of that name is left out |
| locale (`NoticebirdConfig.locale`) | at most 35 characters, a language tag `^[A-Za-z]{2,3}([_-][A-Za-z0-9]{2,8}){0,3}$` (`nl-NL`); another is left out |
| trail | the newest 100 breadcrumbs of the buffer, sanitized as in an event, at most 32 KiB; a breadcrumb the report refuses is left out alone, and the oldest go first until the trail and then the report fit; each counts in `noticebird.dropped_values` |
| whole report | 65,536 bytes (64 KiB) encoded |
| submission window | the platform takes a report up to 7 days after it was captured, and none whose capture time is more than 5 minutes ahead of its clock: `FeedbackRejected(clock)`. A kept report older than 7 days is removed unsent (`FeedbackRejection.expired`) |

`userContext` is checked for its shape only and sent as the host gave it: the platform
may drop values it does not keep. Under `regulatedStrict` the client sends no `user`, no
`userContext` and no locale: such a report carries no identity. Elsewhere its `user` is
the user of `setUser` / `setUserId` as the app gives it: nothing checks it.

### Feedback offline queue

| Bound | Value |
|---|---|
| reports kept | 10 (`FeedbackOfflineStore.maxReports`), the oldest evicted first as `FeedbackRejection.evicted` |
| bytes kept | 20 MiB of report JSON and screenshots together (`FeedbackOfflineStore.maxBytes`) |
| age | 7 days (`FeedbackReport.maxAge`), then removed as `FeedbackRejection.expired` |
| retry | the platform's `Retry-After` (at most 7 days), else 30 s doubling to 6 h, less up to a quarter at random |

`FileFeedbackOfflineStore` and `FileCrashOfflineStore`, the stores `NoticebirdFlutter.start`
keeps in the support directory, are unencrypted, so `regulatedStrict` refuses them and the
start keeps none there; on the web their calls throw, so the start keeps none there either.

## Native crash reports (`noticebird_native`)

| Leaves the device | Never leaves the device |
|---|---|
| Kind and source (enums) | Absolute addresses, register values, memory, instruction bytes |
| Mach exception name, signal name, exception code, termination code (hex), whether the termination reason could be read and its namespace (`FRONTBOARD`) | The termination reason's text, VM region info |
| Frames of the crashed (or hang-attributed, or ANR main) thread only: image index + offset, or a JVM/system symbol | Other threads, thread names, queue names |
| Per referenced image: file name (basename), debug id, architecture, in-app flag | Full paths, images no frame references |
| Exception class and its sanitized message; an Android abort message (not in `regulatedStrict`) | Tombstone log buffers, process arguments |
| Hang duration, when the hang a run ended in began, disk-write bytes, when the run last showed a sign of life | Region format, device model beyond `deviceClass`, pid (used on device only), bundle path, TestFlight cohort |
| The crashed run's app/platform metadata, session id, route template, trail (trail not in `regulatedStrict`) | Identity of any kind; `user`, `extra` |
| Only with `crashDiagnostics: true`, never in `regulatedStrict`: the crashed run's groups of `feedbackContextDiagnostics` | The same groups without the setting: they are then not even asked for |

`diagnostics` of a native crash take the groups, keys and values of a report's
`diagnostics` (above), within 4 KiB (4,096 bytes) encoded: a group or value that breaks a
rule is left out, the last groups go until the whole fits, and `noticebird.dropped_values`
counts both; the note group has no other value here. The groups are those of the last write
of the run ledger: at most every 500 ms while steps are recorded or the route changes, and
when the app comes to or leaves the foreground. They are checked again before they are
sent, and stay on the device when the setting is off by then. The shape of a value is
checked, not its meaning: an account number is a token.

On device: an inbox (≤ 20 reports, hangs and disk writes the first to go, ≤ 30 days,
deleted on delivery) and a run ledger
(≤ 5 runs, ≤ 16 KB per engine file), app-private and excluded from backups; purged after
three launches without native capture configured. At most 10 reports are delivered per
launch.
