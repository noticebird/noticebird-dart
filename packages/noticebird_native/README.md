# noticebird_native

Native crash capture for [`noticebird`](../noticebird), started by
[`noticebird_flutter`](../noticebird_flutter): the crash
reports iOS and Android keep about earlier runs of your app — native crashes,
uncaught Objective-C and JVM exceptions, watchdog and ANR kills, foreground
low-memory kills — delivered to the Noticebird platform as ordinary
events on the next launch.

Add it beside `noticebird_flutter`, from the repository at the same tag, and pass
it to the start. [The shortest path](../../docs/integration.md#the-shortest-path)
has the dependencies, and the upload of the symbols without which a native crash
names no functions.

```dart
await NoticebirdFlutter.start(
  apiUrl: api,
  publishableKey: key,
  appName: 'my_app',
  appPackages: {'my_app'}, // the name in your pubspec.yaml, for Dart errors
  nativeCrashes: NativeCrashCapture(),
);
```

The start delivers the reports of earlier runs; a `background: true` start
only records its run. A host that builds its client itself passes
`nativeCrashes` in its `NoticebirdConfig` and calls
`Noticebird.reportNativeCrashes()` from its UI start only.

| Platform | Source |
|---|---|
| iOS 15+ | MetricKit crash and hang diagnostics; disk-write diagnostics with `diskWrites: true` |
| Android 11+ (API 30) | `ApplicationExitInfo`: native crashes (tombstone frames from API 31), ANR kills, foreground low-memory kills, and a foreground `SIGKILL` as a probable one (`ProbableLowMemoryKill`) |
| Android, every API level | Uncaught JVM exceptions, through a handler that chains to the previous one |
| iOS and Android | A watch of the main thread, in the foreground: a hang of two seconds or more, at most three a run, and the hang a crashed run ended in. `hangs: false` turns it off, with MetricKit's hang diagnostics |
| Web, desktop | Inert |

Nothing of this package runs inside a crashing process, except the JVM
handler, which writes one bounded record and always chains. Reports are
minimized on the device before they are stored — frames are image offsets, no
absolute addresses, registers, other threads, log buffers, paths or identity —
and kept in app-private storage excluded from backups. Debug builds are
excluded unless `includeDebugBuilds: true`.

`crashDiagnostics: true` on the start sends the app's own diagnostics
groups (`feedbackContextDiagnostics`), as the run last had them, with each
report, and as they are then with a Dart error. Off by default, never under
`regulatedStrict`; the groups are written to
the same storage, at most twice a second and 4 KiB.

Declare **Crash Data** in the App Store privacy details and **Crash logs** in
Google Play's Data safety form. The iOS plugin ships a privacy manifest and
uses no required-reason API. It supports Swift Package Manager and CocoaPods.

Full guide: [`docs/integration.md`](../../docs/integration.md) §11, with what a
platform cannot tell. A crash lab for device smokes: [`example/`](example).
