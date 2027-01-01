## 0.11.1

- iOS 27: the reason the system gives for stopping an app is read in its new
  spelling (`<RBSTerminateContext| domain:10 code:0x8BADF00D …`). An app that
  hung until the watchdog stopped it is a `watchdogKill` again; 0.11.0 reported
  a `crash` with an `unrecognized` termination.
- Android: an uncaught Java or Kotlin exception no longer reports the time the
  system's crash dialog was open as a hang of the main thread
  (`mainThreadHang`). A hang that was there before the crash is still told, as
  long as it had lasted by then.

## 0.11.0

Moves with `noticebird` and `noticebird_protocol` 0.11.0: crash events are of
schema 8, which only a platform that reads it accepts.

Changed default:

- `NativeCrashCapture.hangs` is `true` where it was `false`: an app that takes
  0.11.0 starts to report hangs, on both platforms. To keep them out, pass
  `NativeCrashCapture(hangs: false)`.

Changes:

- The steps up to at most 500 ms before the end of a run are kept, also when
  the app is stuck: a change is written at once when the last write is 500 ms
  ago. Until now each change put the write off by 500 ms, so a steady stream of
  steps, or an endless loop, left the run without its last ones.
- iOS: a crash says what its report gave as the reason the process was ended
  (`termination`): `recognized` with its `terminationCode`, `unrecognized` when
  there was a reason without a code the collector could read, `missing` when
  there was none, and the reason's namespace (`FRONTBOARD`, `SIGNAL`). Until now
  an unreadable reason left no trace. The reason's text is not stored and does
  not leave the device. Reports and runs 0.10.1 stored are still read, and a
  report keeps the id 0.10.1 gave it.
- A crash carries the last time its run is known to have lived, read from the
  run ledger.
- Hangs are reported on both platforms. The collector watches the
  main thread, which runs Dart too, while the app is in the foreground. A hang of
  two seconds or more that the app recovers from is one event, at most three a
  run; a crash, a watchdog kill or an ANR says which hang its run ended in
  (`mainThreadHang`); and a run that ended in a hang without a report of the
  system gives one of its own. The system's report of the same hang goes first.
- The watch stops when the last client that started it is closed, or its Flutter
  engine is gone (on iOS, when its `FlutterEngine` is deallocated). Crashes are
  still recorded then.
- A hang that cannot be stored, on a full disk, is kept for a later start: one a
  run, so the run's next hang takes its place.
- Android: a crash the JVM handler records names the version and build it is of,
  so it is reported also when its run could not be recorded, once Dart started in
  another run of that build.
- iOS: a MetricKit hang shorter than two seconds is no longer reported.
- While the watch runs, a run's last sign of life is at most five seconds old,
  also when the app did nothing or was stuck.
- The run ledger keeps the app's diagnostics groups with a run's route and
  trail, when the start has `crashDiagnostics: true`, and a crash of that
  run carries them. An engine file 0.10.1 wrote still reads.
- A full inbox drops hangs and disk writes before crashes, and crashes are
  delivered first.

## 0.10.1

- The example imports `package:material_ui/material_ui.dart`, since Flutter
  3.50 deprecates `package:flutter/material.dart` and `flutter analyze`
  failed on it. No change to the plugin.

## 0.10.0

- Android: an exit `REASON_SIGNALED` with status `SIGKILL` (9) while in the
  foreground (importance 100) is reported as a probable low-memory kill:
  `kind: memoryKill` with `signal: SIGKILL`, which `noticebird` 0.10.0 names
  `ProbableLowMemoryKill`. Some vendors' low-memory killers (Samsung among
  them) leave such an exit instead of `REASON_LOW_MEMORY`, so these kills
  went unreported. Other signals, and a `SIGKILL` below the foreground,
  stay unreported.
- The Android library and the example build with the Android Gradle Plugin
  9.1.1, the least Flutter 3.50 takes.

## 0.9.1

- Builds with the iOS 27 SDK (Xcode 27): the diagnostic the MetricKit
  collector hands the normalizer is `NativeDiagnosticReport`, since MetricKit
  now declares a `DiagnosticReport` of its own and the plugin's Swift no
  longer compiled ("'DiagnosticReport' is ambiguous for type lookup"). No
  change to what is collected or sent.

## 0.9.0

- Moves with `noticebird` 0.9.0 and `noticebird_protocol` 0.9.0. A native
  crash carries no dependency: `dependencyOf` is not asked about one.

## 0.8.0

- Moves with `noticebird` 0.8.0 and `noticebird_protocol` 0.8.0. The run
  ledger stores breadcrumbs of protocol v2; its engine file keeps
  `version: 1`. A crumb a run of 0.7.0 recorded does not read, so the
  crash of such a run is reported with an empty trail, each such crumb
  counted in its `breadcrumbDrops`. The engine file keeps what the client
  and the ledger left out of the run's trail (`breadcrumbDrops`), and the
  crash carries it.

## 0.7.0

- Moves with `noticebird` 0.7.0 and `noticebird_protocol` 0.7.0, whose
  removals (the reporter assertion of a feedback report) this package
  never used; no change of its own. The podspec and the Android library
  read 0.7.0 from the pubspec.

## 0.6.0

- Moves with `noticebird` 0.6.0 and `noticebird_protocol` 0.6.0, whose
  removals (`CrashEvent.maxTags`, `TypedBreadcrumb.maxDataTags`,
  `CrashEvent.userId`, `CrashEvent.userIdPattern`) this package never used;
  no change of its own. Its run ledger already left a breadcrumb the
  protocol refuses out of the crashed run's trail alone in 0.5.0; what
  `noticebird` 0.6.0 adds, the same for the run state it hands a
  collector and for the native crash event built from a collector's
  record, matters only for a custom `NativeCrashCollector`. The podspec
  and the Android library read 0.6.0 from the pubspec.

## 0.5.0

- Moves with `noticebird` 0.5.0 and `noticebird_flutter` 0.5.0; no change of
  its own. The podspec and the Android library read the package's version
  from its pubspec (they still said 0.3.0). The crash lab example takes
  `NOTICEBIRD_API_URL`, the API's base, in place of `NOTICEBIRD_INGEST_URL`.

## 0.4.0

- Moves with `noticebird` 0.4.0 and the new `noticebird_flutter` 0.4.0; no
  change of its own. `NoticebirdFlutter.start(nativeCrashes:
  NativeCrashCapture())` delivers the reports of earlier runs, in place of
  `noticebird`'s removed `run()`. While crash uploads are off (a client
  without a transport), the client claims no report, so a later build that
  uploads still sends them.

## 0.3.0

- Moves with `noticebird` 0.3.0 and `noticebird_protocol` 0.3.0.
  `reportNativeCrashes` now returns `CaptureResult`s, a change of
  `noticebird`'s API: a host that reads its results reads their `outcome`.
- `NativeCrashCapture.withPlatform`, `NativeCrashCapture.methodChannelName`
  and `NativeCrashCapture.eventChannelName` are no longer public: they were
  the package's own test seams. The channels' names, the native contract,
  are unchanged.
- A native record's images and frames, and the run ledger's app, platform
  and breadcrumbs, are read by the package itself and checked by the
  protocol's `NativeCrashInfo.check`, `AppMetadata.check`,
  `PlatformMetadata.check` and `TypedBreadcrumb.check`, since the protocol
  no longer reads JSON. What a record or a ledger file may hold is
  unchanged.

## 0.2.0

- Moves with `noticebird` 0.2.0 and `noticebird_protocol` 0.2.0; no change of
  its own.

## 0.1.0

First public release.
