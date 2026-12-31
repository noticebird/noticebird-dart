# noticebird_cli

One command for a release pipeline that uploads every symbol file of a
Flutter build to [Noticebird](https://noticebird.com), for iOS and Android,
Flutter's engine included. It fails when one is missing.

It is pure Dart and no part of the app: a development dependency, from the
repository at the release's tag, as
[the shortest path](../../docs/integration.md#the-shortest-path) in the
integration guide shows.

```sh
flutter build ipa            # or: flutter build appbundle
NOTICEBIRD_UPLOAD_KEY=… dart run noticebird_cli upload-symbols
```

```
iOS 1.4.0 (57): build/ios/archive/Runner.xcarchive
Uploaded: Runner arm64 4c4c44c455553144a151d52ed4c20b4e
Uploaded: App arm64 c51303967f6a28da6dac9f277f551684
Already there: Flutter arm64 4c4c444f55553144a1ad617e685fe335
```

Run it in the folder of the app, on the machine that made the build. The key
is the project's **upload key** (`noticebird_sk_…`), a secret of the pipeline.
It is read from the environment only, since an argument shows in lists of
processes and in logs. The key the app sends with (`noticebird_pk_…`) is
refused.

## What it does

1. **Reads the app as it is shipped**: the `.xcarchive`, `.ipa` or `.app` in
   `build/ios`, the `.aab` and `.apk` in `build/app/outputs`. Every native
   binary in it, for each architecture, has a debug id, and each needs a file
   with the same id. The version and build come from the app too, as its
   reports name them, so `--build-number` is followed. Debug builds are left
   out, and so is a watch app.
2. **Finds the symbols** anywhere in the `build` folder: dSYMs, native
   libraries that still have their symbols, Gradle's `native-debug-symbols.zip`
   and what the app bundle carries. A file is taken for the debug id in it,
   never for its name, so one of an earlier build is not mistaken for this
   one's, and a stripped library is not mistaken for its symbols.
3. **Asks for R8's mapping** when the app was minified: R8 writes the id of
   the mapping into the code, and `mapping.txt` has to have that id.
4. **Downloads the engine's symbols** when the build does not have them, from
   where Flutter gets its engine (`FLUTTER_STORAGE_BASE_URL` is followed, over
   https), for the Flutter SDK in the app's `.dart_tool/package_config.json`.
   They count only when their debug id is that of the engine in the app.
5. **Uploads** what Noticebird does not have yet, at most three files at a
   time, and waits until each has been checked. A broken upload goes on where
   it was.

What is found is uploaded also when something else is missing. The files that
are there are right either way, and the next run skips them.

Nothing else leaves the machine: only files that are symbols of the shipped
app by their own bytes, each packed on its own.

## Options

| Option | |
|---|---|
| `--platform` | `ios`, `android`: this platform must have a build. Without it, each that has one is done. |
| `--artifact` | The app to judge, when it is not where Flutter puts it, or an older one lies beside it. May be repeated. |
| `--symbols` | A folder or archive to look in besides `build`, such as the one given to `--split-debug-info`. May be repeated. |
| `--accept-missing` | A binary that may go without symbols, by its file name. May be repeated. |
| `--api-url` | Another Noticebird API than the hosted one, over https; http only on this machine (`localhost`). |
| `--timeout` | How many minutes the command may take, 30 by default. |
| `--dry-run` | Says what would be uploaded and what is missing. It needs no key and sends nothing; the engine's symbols are still downloaded when the build lacks them. |

The exit code is 0 when every file is on the server and checked, 1 when one is
missing or was not uploaded, a key the server refuses included, and 64 for a
wrong option or a missing or malformed key.

## When a file is missing

The command names the binary, its architecture and debug id, and what to do:

- **Your own code or a pod** (iOS): build the Release configuration with Debug
  Information Format "DWARF with dSYM File".
- **`libapp.so`**, the Dart code on Android: Flutter before 3.42 strips it
  before Gradle sees it. Build with
  `--extra-gen-snapshot-options=--no-strip`.
- **A library without a debug id**: link it with `-Wl,--build-id=sha1`.
- **A framework or library that came without symbols**: ask its maker for
  them and pass them with `--symbols`. If there are none, name it:
  `--accept-missing libexample.so`. Its frames stay without names, and every
  run says so. There is no option that accepts everything.
- **A binary that cannot be read**: a file in the app that starts as a native
  binary but is damaged, or of a kind the command does not know, or that does
  not open. Its debug id is unknown. Build the app again; one its maker ships
  so is accepted by its name, like the one above.

`names without lines` after a file means its symbols name the functions and
not the lines, as Gradle's `.sym` files do.

## Not covered

- Source maps of a web build.
- The names `--obfuscate` gives to Dart types, such as the type of an error.
- Dart errors of a build with `--split-debug-info`: they arrive without stack
  frames, and no upload brings those back.
- macOS, Windows and Linux builds, profile builds, and an engine you built
  yourself, unless its symbols are in a `--symbols` folder.
