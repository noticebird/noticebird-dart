# Noticebird for Dart and Flutter

Crash reporting and user feedback for Flutter apps, sent to
[Noticebird](https://noticebird.com).

A Flutter app depends on `noticebird_flutter` and starts it once:

```dart
Future<void> main() async {
  await NoticebirdFlutter.start(
    apiUrl: CrashHttpTransport.hostedApiUrl,
    publishableKey: 'noticebird_pk_…', // your project's; it can only send
    appName: 'my_app',
    appPackages: {'my_app'}, // the name in your pubspec.yaml
  );
  runApp(const MyApp());
}

// The navigator that holds the app's pages:
MaterialApp(
  navigatorObservers: [NoticebirdNavigatorObserver(tracksRouteTemplate: true)],
);
```

A report then points at the first line of the app's own code and names the
screens shown before it; with `noticebird_bloc` it names the bloc that failed too.

For native crashes and hangs that explain themselves too, follow
[the shortest path](docs/integration.md#the-shortest-path) of the guide: the
packages (they are not on pub.dev), one start, one line for bloc, and one command
in the release pipeline.

This workspace contains the Noticebird packages:

- `packages/noticebird_flutter` — the package a Flutter app depends on: one
  start wires the client, the error handlers, navigation breadcrumbs, the
  offline stores and their delivery;
- `packages/noticebird` — the pure-Dart client it starts: capture,
  breadcrumbs, identity, the offline queues and user feedback;
- `packages/noticebird_bloc` — an optional add-on, pure Dart: the state
  changes and failures of an app's blocs and cubits as breadcrumbs, with one line;
- `packages/noticebird_cli` — for the release pipeline, pure Dart: one command
  that uploads every symbol file of a build, and fails when one is missing;
- `packages/noticebird_protocol` — the pure-Dart, versioned event protocol it
  writes;
- `packages/noticebird_native` — an optional add-on plugin that delivers the
  native crash reports iOS (MetricKit) and Android (`ApplicationExitInfo`, a
  chaining JVM handler) keep about earlier runs.

Start with [`docs/integration.md`](docs/integration.md) and the package
READMEs. An AI coding agent integrating the SDK can use the
[`noticebird` skill](skills/noticebird/SKILL.md).

## Checks

Run `fvm flutter pub get` from the workspace root, then the Dart tests in
`packages/noticebird_protocol`, `packages/noticebird`,
`packages/noticebird_bloc` and `packages/noticebird_cli`, and the Flutter
tests in `packages/noticebird_flutter`, `packages/noticebird_native` and their
examples. The native collectors have their own tests: `swift test` in
`packages/noticebird_native/ios/noticebird_native/NativeCrashNormalizer` and
`./gradlew :noticebird_native:testDebugUnitTest` in
`packages/noticebird_native/example/android`. [`CONTRIBUTING.md`](CONTRIBUTING.md)
lists the commands.
