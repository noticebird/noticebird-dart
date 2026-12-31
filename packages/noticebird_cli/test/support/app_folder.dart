import 'dart:io';

import 'package:noticebird_cli/src/cli.dart';
import 'package:noticebird_cli/src/debug_file_api.dart';
import 'package:test/test.dart';

import 'fixtures.dart';

const engineId = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const pluginId = 'cccccccccccccccccccccccccccccccccccccccc';
const engineUuid = 'dddddddddddddddddddddddddddddddd';
const appUuid = 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';

const bundlePath = 'build/app/outputs/bundle/release/app-release.aab';
const apkPath = 'build/app/outputs/flutter-apk/app-release.apk';
const archivePath = 'build/ios/archive/Runner.xcarchive';
const nativeLibs =
    'build/app/intermediates/merged_native_libs/release/mergeReleaseNativeLibs/'
    'out/lib/arm64-v8a';

/// What a run of the command left behind.
typedef Run = ({int exitCode, String out, String err});

/// An app's folder after a build, in a folder of the test's own.
final class AppFolder {
  AppFolder() : directory = Directory.systemTemp.createTempSync('app-') {
    addTearDown(() => directory.deleteSync(recursive: true));
  }

  final Directory directory;
  final Map<String, String> environment = {};

  File file(String path) => File('${directory.path}/$path');

  void write(String path, List<int> bytes) => file(path)
    ..createSync(recursive: true)
    ..writeAsBytesSync(bytes);

  void delete(String path) => file(path).deleteSync();

  /// An app bundle with the app's, the engine's and a plugin's library for
  /// arm64, and the libraries with their symbols where Gradle leaves them.
  /// [metadata] are the files the bundle has below `BUNDLE-METADATA`.
  void buildAndroid({
    String version = '1.4.0',
    String build = '57',
    String dex = 'classes-plain.dex',
    Map<String, List<int>> metadata = const {},
  }) {
    write(
      bundlePath,
      zipOf({
        'base/manifest/AndroidManifest.xml': bundleManifest(
          versionName: version,
          versionCode: build,
        ),
        'base/dex/classes.dex': fixture(dex),
        for (final MapEntry(key: name, value: id) in _libraries.entries)
          'base/lib/arm64-v8a/$name': library(id, 'add-arm64.so.stripped'),
        'base/assets/flutter_assets/AssetManifest.bin': [1, 2, 3],
        for (final MapEntry(:key, :value) in metadata.entries)
          'BUNDLE-METADATA/$key': value,
      }),
    );
    _libraries.forEach((name, id) => write('$nativeLibs/$name', library(id)));
  }

  static const _libraries = {
    'libapp.so': elfArm64Id,
    'libflutter.so': engineId,
    'libplugin.so': pluginId,
  };

  /// An archive with the app, its Dart code and the engine, for arm64, and
  /// the dSYM of each.
  void buildIos() {
    const app = '$archivePath/Products/Applications/Runner.app';
    write('$app/Info.plist', fixture('Info.plist'));
    write('$archivePath/Info.plist', fixture('Info.xml.plist'));
    _binaries.forEach((path, id) {
      final name = path.split('/').last;
      write('$app/$path', machO(id));
      write(
        '$archivePath/dSYMs/$name.dSYM/Contents/Resources/DWARF/$name',
        machO(id, 'Add.dwarf'),
      );
    });
  }

  static const _binaries = {
    'Runner': machOArm64Id,
    'Frameworks/App.framework/App': appUuid,
    'Frameworks/Flutter.framework/Flutter': engineUuid,
  };

  static List<int> library(String id, [String name = 'add-arm64.so']) =>
      withDebugId(fixture(name), elfArm64Id, id);

  static List<int> machO(String id, [String name = 'Add']) =>
      withDebugId(arm64Of(fixture(name)), machOArm64Id, id);

  /// Runs `upload-symbols` here with [options].
  Future<Run> uploadSymbols([List<String> options = const []]) =>
      run(['upload-symbols', ...options]);

  Future<Run> run(List<String> arguments) async {
    final out = <String>[];
    final err = <String>[];
    final exitCode = await runCli(
      arguments,
      environment: environment,
      directory: directory,
      out: out.add,
      err: err.add,
      pace: const Pace(
        retry: Duration(milliseconds: 1),
        poll: Duration(milliseconds: 5),
      ),
    );
    return (exitCode: exitCode, out: out.join('\n'), err: err.join('\n'));
  }
}
