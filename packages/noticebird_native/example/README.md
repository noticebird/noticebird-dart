# Native crash lab

The example app of `noticebird_native`: deliberate native crashes and hangs, on
[the shortest path](../../../docs/integration.md#the-shortest-path) of the
integration guide. The marked regions of `lib/main.dart` are the guide's own
code, and `test/shortest_path_test.dart` fails when one changes without the
other. So `appPackages` names `my_app` there: to see a Dart error point at a
line of the lab, put `noticebird_native_example` in its place. The same test
ends a run in the loop below and checks the event the next start sends.

## Run

Use a **profile or release** build: a debug build records its run and delivers
no native crash.

```sh
# Reports go to your project: put its publishable key in lib/main.dart first.
flutter run --release

# Without a project: nothing is sent, and the first page shows each event.
flutter run --profile -t lib/main_on_screen.dart
```

## Smokes

1. Type a note, open *Crashes* or *Hangs*, and tap a button. A crash dies after a
   second, once the trail is written:
   - *abort() through dart:ffi* (SIGABRT) and *Write to address 0* (SIGSEGV,
     `EXC_BAD_ACCESS` on iOS), both platforms;
   - Android: *Uncaught JVM exception*; iOS: *Uncaught Objective-C exception*;
   - *Loop in Dart without end*: the app hangs until the system or you end it. On
     Android, touch the screen until the "isn't responding" dialog appears and
     choose *Close app* (an ANR kill; only a killed process leaves an ANR record);
   - *Block the main thread*: 30 s on Android, where the same dialog can appear,
     and 5 s on iOS, where the app lives on.
2. Start the app again. On Android (API 30+) the report is read at start. On iOS,
   MetricKit delivers it after launch: within a minute, or a day later. A hang
   without a report of the system waits a day after the next start there.
   The event is fatal for a crash, with the earlier run's session, its route
   (`/crashes` or `/hangs`) and its trail: the last state of `NoteCubit` and
   `LabBloc`, and not the note's text.
3. Start it a third time: nothing new is delivered (the report was settled; a
   resend would be a replay on the platform).

On the platform, the issue shows the *Native* chip, the frames as
`#01  noticebird_native_example  +0x…`, and the trail of the crashed run.

Expected per platform: iOS 15+ delivers both crashes; Android API 31+ delivers
both with frames, API 30 without frames, and below API 30 nothing (only JVM
exceptions are captured there).

## A recorded MetricKit payload for the normalizer's fixtures

On iOS the lab also keeps every MetricKit diagnostic payload it receives, raw,
in its `Documents/metrickit/` folder (only the lab does this; the plugin never
stores a raw report). After a device smoke, copy the files in Finder: the
iPhone → *Files* → *noticebird_native_example* → `metrickit`. Strip the
device-identifying metadata (`deviceType`, `regionFormat`, `osVersion` build,
`bundleIdentifier`) before adding one to
`ios/noticebird_native/NativeCrashNormalizer/Tests/NativeCrashNormalizerTests/Fixtures/`.

