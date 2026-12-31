import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

import 'support/app_folder.dart';
import 'support/fixtures.dart';

/// What is asked of a build before anything is sent: every test is a dry
/// run, without a key and without a server.
void main() {
  late AppFolder app;

  setUp(() => app = AppFolder());

  Future<Run> dryRun([List<String> options = const []]) =>
      app.uploadSymbols(['--dry-run', ...options]);

  group('an Android build', () {
    setUp(() => app.buildAndroid());

    test(
      'is complete with the library with symbols of each it ships',
      () async {
        final run = await dryRun();
        expect(run.err, isEmpty);
        expect(
          run.out.split('\n'),
          unorderedEquals([
            'Android 1.4.0 (57): $bundlePath',
            'Would upload: libapp.so arm64 $elfArm64Id',
            'Would upload: libflutter.so arm64 $engineId',
            'Would upload: libplugin.so arm64 $pluginId',
          ]),
        );
        expect(run.exitCode, 0);
      },
    );

    test('misses a library whose symbols are of another build', () async {
      app.write('$nativeLibs/libplugin.so', AppFolder.library('ab' * 20));
      final run = await dryRun();
      expect(run.exitCode, 1);
      expect(run.err, contains('Missing: libplugin.so arm64 $pluginId.'));
      expect(run.err, contains('--accept-missing libplugin.so'));
      expect(run.out, contains('Would upload: libapp.so'));
      expect(run.out, isNot(contains('Would upload: libplugin.so')));
    });

    test(
      'misses a library that lies there stripped, as it is shipped',
      () async {
        app.write(
          '$nativeLibs/libplugin.so',
          AppFolder.library(pluginId, 'add-arm64.so.stripped'),
        );
        expect((await dryRun()).err, contains('Missing: libplugin.so'));
      },
    );

    test('says how to build when the Dart code has no symbols', () async {
      app.delete('$nativeLibs/libapp.so');
      final run = await dryRun();
      expect(run.exitCode, 1);
      expect(run.err, contains('Missing: libapp.so arm64 $elfArm64Id.'));
      expect(run.err, contains('--extra-gen-snapshot-options=--no-strip'));
    });

    test('takes what --split-debug-info wrote, in the build folder or in one '
        'that is named', () async {
      app.delete('$nativeLibs/libapp.so');
      app.write(
        'build/symbols/app.android-arm64.symbols',
        fixture('add-arm64.so'),
      );
      expect((await dryRun()).exitCode, 0);

      app.delete('build/symbols/app.android-arm64.symbols');
      app.write('elsewhere/app.android-arm64.symbols', fixture('add-arm64.so'));
      expect((await dryRun()).exitCode, 1);
      expect((await dryRun(['--symbols', 'elsewhere'])).exitCode, 0);
    });

    test('takes the symbols Gradle packed, and says when they have no '
        'lines', () async {
      app.delete('$nativeLibs/libplugin.so');
      app.write(
        'build/app/outputs/native-debug-symbols/release/'
        'native-debug-symbols.zip',
        zipOf({
          'arm64-v8a/libplugin.so.sym': AppFolder.library(
            pluginId,
            'add-arm64.so.sym',
          ),
        }),
      );
      expect(
        (await dryRun()).out,
        contains(
          'Would upload: libplugin.so arm64 $pluginId, names without lines',
        ),
      );
    });

    test('prefers symbols with lines over names alone', () async {
      app.write(
        'build/a-first/libplugin.so',
        AppFolder.library(pluginId, 'add-arm64.so.sym'),
      );
      expect(
        (await dryRun()).out.split('\n'),
        contains('Would upload: libplugin.so arm64 $pluginId'),
      );
    });

    test('accepts a library by its name, and says so', () async {
      app.delete('$nativeLibs/libplugin.so');
      final run = await dryRun(['--accept-missing', 'libplugin.so']);
      expect(run.exitCode, 0);
      expect(
        run.out,
        contains('Accepted without symbols: libplugin.so arm64 $pluginId'),
      );
      expect(run.err, isEmpty);
    });

    test('accepts no other library with it', () async {
      app.delete('$nativeLibs/libplugin.so');
      app.delete('$nativeLibs/libapp.so');
      final run = await dryRun(['--accept-missing', 'libplugin.so']);
      expect(run.exitCode, 1);
      expect(run.err, contains('Missing: libapp.so'));
    });

    test('says when an accepted library has its symbols after all', () async {
      final run = await dryRun(['--accept-missing', 'libplugin.so']);
      expect(run.exitCode, 0);
      expect(run.out, contains('Not needed: --accept-missing libplugin.so'));
      expect(run.out, contains('Would upload: libplugin.so'));
    });

    test('names a library that was linked without a build id', () async {
      app.write(
        apkPath,
        zipOf({
          'AndroidManifest.xml': apkManifest(
            versionName: '1.4.0',
            versionCode: 57,
          ),
          'lib/arm64-v8a/libold.so': fixture('add-without-id.so'),
        }, stored: true),
      );
      final run = await dryRun();
      expect(run.exitCode, 1);
      expect(run.err, contains('Missing: libold.so armv7 without a debug id.'));
      expect(run.err, contains('--build-id=sha1'));
    });

    group('that ships a library nothing can read', () {
      /// An APK beside the bundle, with [plugin] as one of its libraries.
      void ship(List<int> plugin, {bool stored = false}) => app.write(
        apkPath,
        zipOf({
          'AndroidManifest.xml': apkManifest(
            versionName: '1.4.0',
            versionCode: 57,
          ),
          'lib/arm64-v8a/libapp.so': AppFolder.library(elfArm64Id),
          'lib/arm64-v8a/libdamaged.so': plugin,
        }, stored: stored),
      );

      test('fails and names it, and accepts it by its name only', () async {
        ship(AppFolder.library('ab' * 20).sublist(0, 64));
        final run = await dryRun();
        expect(run.exitCode, 1);
        expect(
          run.err,
          contains('Missing: libdamaged.so, which cannot be read.'),
        );
        expect(run.err, contains('--accept-missing libdamaged.so'));
        expect(run.out, contains('Would upload: libapp.so'));

        expect((await dryRun(['--accept-missing', 'libother.so'])).exitCode, 1);
        final accepted = await dryRun(['--accept-missing', 'libdamaged.so']);
        expect(accepted.exitCode, 0);
        expect(
          accepted.out,
          contains('Accepted without symbols: libdamaged.so'),
        );
      });

      test('also when the archive has lost it', () async {
        ship(AppFolder.library('ab' * 20), stored: true);
        app.write(
          apkPath,
          withDebugId(
            app.file(apkPath).readAsBytesSync(),
            'ab' * 20,
            'ac' * 20,
          ),
        );
        final run = await dryRun();
        expect(run.exitCode, 1);
        expect(run.err, contains('Missing: libdamaged.so'));
        expect(
          (await dryRun(['--accept-missing', 'libdamaged.so'])).exitCode,
          0,
        );
      });

      test('but asks nothing of a file that is no binary', () async {
        ship(utf8.encode('#!/system/bin/sh\n'));
        expect((await dryRun()).exitCode, 0);
      });
    });

    test('takes no damaged file for the symbols, wherever it lies', () async {
      final symbols = app.file('$nativeLibs/libplugin.so').readAsBytesSync();
      app
        ..write(
          '$nativeLibs/libplugin.so',
          symbols.sublist(0, symbols.length - 1),
        )
        ..write('elsewhere/cut.so', symbols.sublist(0, 64));
      final run = await dryRun(['--symbols', 'elsewhere/cut.so']);
      expect(run.exitCode, 1);
      expect(run.err, contains('Missing: libplugin.so arm64 $pluginId.'));
      app.write('elsewhere/whole.so', symbols);
      expect((await dryRun(['--symbols', 'elsewhere'])).exitCode, 0);
    });

    test('says which archive of symbols is damaged, and goes on with the '
        'rest', () async {
      app.delete('$nativeLibs/libplugin.so');
      const packed = 'build/native-debug-symbols.zip';
      final archive = zipOf({
        'arm64-v8a/libplugin.so.sym': AppFolder.library(pluginId),
      }, stored: true);
      app.write(packed, archive..[archive.length ~/ 2] ^= 0xff);
      final run = await dryRun();
      expect(run.exitCode, 1);
      expect(run.err, contains('Missing: libplugin.so arm64 $pluginId.'));
      expect(run.err, contains('cannot be taken out of $packed'));
      expect(run.out, contains('Would upload: libapp.so'));
    });

    test('takes the good file beside a damaged one of the same name', () async {
      app.delete('$nativeLibs/libplugin.so');
      final plugin = AppFolder.library(pluginId);
      final archive = zipOf({
        'armeabi-v7a/libplugin.so.sym': plugin,
        'arm64-v8a/libplugin.so.sym': plugin,
      }, stored: true);
      app.write('build/native-debug-symbols.zip', archive..[500] ^= 0xff);
      final run = await dryRun(['--accept-missing', 'libplugin.so']);
      expect(run.out, contains('Would upload: libplugin.so arm64 $pluginId'));
      expect(run.out, contains('Not needed: --accept-missing libplugin.so'));
      expect(run.exitCode, 0);
    });

    test('says which damaged file may have held the lines', () async {
      app.delete('$nativeLibs/libplugin.so');
      final archive = zipOf({
        'whole/libplugin.so': AppFolder.library(pluginId),
        'names/libplugin.so.sym': AppFolder.library(
          pluginId,
          'add-arm64.so.sym',
        ),
      }, stored: true);
      app.write('build/native-debug-symbols.zip', archive..[500] ^= 0xff);
      final run = await dryRun();
      expect(run.out, contains('$pluginId, names without lines'));
      expect(run.err, contains('The file libplugin.so cannot be taken out of'));
      expect(run.exitCode, 0);
    });

    test('is not fooled by a link to a file outside the build', () async {
      app.write('private/libplugin.so', AppFolder.library(pluginId));
      app.delete('$nativeLibs/libplugin.so');
      Link(
        '${app.directory.path}/$nativeLibs/libplugin.so',
      ).createSync(app.file('private/libplugin.so').path);
      expect((await dryRun()).err, contains('Missing: libplugin.so'));
    });
  });

  group('the R8 mapping', () {
    const mapping = 'build/app/outputs/mapping/release/mapping.txt';

    test('is needed when the code of the build names one', () async {
      app.buildAndroid(dex: 'classes-minified.dex');
      final run = await dryRun();
      expect(run.exitCode, 1);
      expect(run.err, contains('Missing: R8 mapping $mappingId.'));
    });

    test('is the one with the id the code names', () async {
      app.buildAndroid(dex: 'classes-minified.dex');
      app.write(
        mapping,
        ascii.encode(
          ascii
              .decode(fixture('mapping.txt'))
              .replaceAll(mappingId, 'f' * mappingId.length),
        ),
      );
      expect((await dryRun()).exitCode, 1);
      app.write(mapping, fixture('mapping.txt'));
      final run = await dryRun();
      expect(run.exitCode, 0);
      expect(run.out, contains('Would upload: R8 mapping $mappingId'));
    });

    test('is taken from the app bundle, which carries it', () async {
      app.buildAndroid(
        dex: 'classes-minified.dex',
        metadata: {
          'com.android.tools.build.obfuscation/proguard.map': fixture(
            'mapping.txt',
          ),
        },
      );
      expect((await dryRun()).exitCode, 0);
    });

    test('is found beside a damaged one in the same archive', () async {
      app.buildAndroid(dex: 'classes-minified.dex');
      final archive = zipOf({
        'old/mapping.txt': fixture('mapping.txt'),
        'release/mapping.txt': fixture('mapping.txt'),
      }, stored: true);
      app.write('build/mappings.zip', archive..[200] ^= 0xff);
      final run = await dryRun();
      expect(run.err, isEmpty);
      expect(run.out, contains('Would upload: R8 mapping $mappingId'));
    });

    test('is not needed when only a library went through R8', () async {
      app.buildAndroid(dex: 'classes-plain.dex');
      app.write(mapping, fixture('mapping.txt'));
      final run = await dryRun();
      expect(run.exitCode, 0);
      expect(run.out, isNot(contains('mapping')));
    });
  });

  group('an iOS build', () {
    setUp(() => app.buildIos());

    test('is complete with the dSYM of each binary it ships', () async {
      final run = await dryRun();
      expect(run.err, isEmpty);
      expect(
        run.out.split('\n'),
        unorderedEquals([
          'iOS 1.4.0 (57): $archivePath',
          'Would upload: Runner arm64 $machOArm64Id',
          'Would upload: App arm64 $appUuid',
          'Would upload: Flutter arm64 $engineUuid',
        ]),
      );
      expect(run.exitCode, 0);
    });

    test(
      'misses a framework without its dSYM, for each architecture',
      () async {
        app.write(
          '$archivePath/Products/Applications/Runner.app/Frameworks/'
          'Closed.framework/Closed',
          withDebugId(
            withDebugId(fixture('Add'), machOArm64Id, 'a1' * 16),
            machOX64Id,
            'a2' * 16,
          ),
        );
        final run = await dryRun();
        expect(run.exitCode, 1);
        expect(run.err, contains('Missing: Closed arm64 ${'a1' * 16}.'));
        expect(run.err, contains('Missing: Closed x86_64 ${'a2' * 16}.'));
        expect(run.err, contains('DWARF with dSYM File'));
        expect((await dryRun(['--accept-missing', 'Closed'])).exitCode, 0);
      },
    );

    test('misses the damaged half of a framework, and only that one', () async {
      const closed = 'Frameworks/Closed.framework/Closed';
      final universal = withDebugId(
        withDebugId(fixture('Add'), machOArm64Id, 'a1' * 16),
        machOX64Id,
        'a2' * 16,
      );
      final x64 = ByteData.sublistView(universal);
      final slice = x64.getUint32(8) == 0x01000007 ? 8 : 28;
      universal[x64.getUint32(slice + 8)] = 0;
      app
        ..write(
          '$archivePath/Products/Applications/Runner.app/$closed',
          universal,
        )
        ..write(
          '$archivePath/dSYMs/Closed.dSYM/Contents/Resources/DWARF/Closed',
          AppFolder.machO('a1' * 16, 'Add.dwarf'),
        );
      final run = await dryRun();
      expect(run.exitCode, 1);
      expect(run.out, contains('Would upload: Closed arm64 ${'a1' * 16}'));
      expect(run.err, contains('Missing: Closed, which cannot be read.'));
      expect((await dryRun(['--accept-missing', 'Closed'])).exitCode, 0);
    });

    test('does not ask for a watch app, which sends no reports', () async {
      app.write(
        '$archivePath/Products/Applications/Runner.app/Watch/W.app/W',
        AppFolder.machO('a3' * 16),
      );
      expect((await dryRun()).exitCode, 0);
    });

    test('is read from an .ipa as well', () async {
      const inArchive = '$archivePath/Products/Applications/Runner.app';
      final ipa = zipOf({
        for (final path in [
          'Info.plist',
          'Runner',
          'Frameworks/App.framework/App',
        ])
          'Payload/Runner.app/$path': app
              .file('$inArchive/$path')
              .readAsBytesSync(),
      });
      app.write('shipped/app.ipa', ipa);
      final run = await dryRun(['--artifact', 'shipped/app.ipa']);
      expect(run.exitCode, 0);
      expect(run.out, contains('iOS 1.4.0 (57): shipped/app.ipa'));
      expect(run.out, contains('Would upload: Runner arm64 $machOArm64Id'));
      expect(run.out, isNot(contains('Flutter')));
    });
  });

  group('which build', () {
    test('each platform that has one is done', () async {
      app
        ..buildAndroid()
        ..buildIos();
      final run = await dryRun();
      expect(run.exitCode, 0);
      expect(run.out, contains('Would upload: libapp.so'));
      expect(run.out, contains('Would upload: Runner'));
    });

    test('--platform does that one and fails when it has none', () async {
      app
        ..buildAndroid()
        ..buildIos();
      final android = await dryRun(['--platform', 'android']);
      expect(android.exitCode, 0);
      expect(android.out, isNot(contains('Runner')));

      app = AppFolder()..buildAndroid();
      final ios = await dryRun(['--platform', 'ios']);
      expect(ios.exitCode, 1);
      expect(ios.err, contains('no release build for iOS'));
    });

    test('without one the command fails', () async {
      final run = await dryRun();
      expect(run.exitCode, 1);
      expect(run.err, contains('There is no release build here.'));
    });

    test('a debug build is no release build', () async {
      app.write(
        apkPath,
        zipOf({
          'AndroidManifest.xml': apkManifest(
            versionName: '1.4.0',
            versionCode: 57,
          ),
          'lib/arm64-v8a/libflutter.so': AppFolder.library(engineId),
          'assets/flutter_assets/kernel_blob.bin': [0],
        }),
      );
      expect((await dryRun()).err, contains('There is no release build here.'));
      expect(
        (await dryRun(['--artifact', apkPath])).err,
        contains('is a debug build'),
      );
    });

    test('an app left over from an earlier build is hinted at', () async {
      app.buildAndroid();
      app.write(
        apkPath,
        zipOf({
          'AndroidManifest.xml': apkManifest(
            versionName: '1.3.0',
            versionCode: 56,
          ),
          'lib/arm64-v8a/libapp.so': AppFolder.library('9' * 40),
        }),
      );
      final run = await dryRun();
      expect(run.exitCode, 1);
      expect(run.err, contains('left over from an earlier build'));
      expect((await dryRun(['--artifact', bundlePath])).exitCode, 0);
    });

    test('a file that is no app, or is not there, is named', () async {
      app.write('notes.zip', zipOf({'notes.txt': utf8.encode('x')}));
      app.write('text.ipa', utf8.encode('no archive'));
      for (final (path, words) in [
        ('notes.zip', 'notes.zip holds no app'),
        ('text.ipa', 'text.ipa is no zip archive'),
        ('gone.ipa', 'There is no gone.ipa.'),
      ]) {
        final run = await dryRun(['--artifact', path]);
        expect(run.exitCode, 1);
        expect(run.err, contains(words));
      }
    });
  });

  group("the engine's symbols", () {
    const revision = '0123456789abcdef0123456789abcdef01234567';
    late HttpServer storage;
    late List<String> asked;
    late Map<String, List<int>> served;

    setUp(() async {
      app.buildAndroid();
      app.delete('$nativeLibs/libflutter.so');
      app.write(
        '.dart_tool/package_config.json',
        utf8.encode(
          jsonEncode({
            'configVersion': 2,
            'packages': [
              {'name': 'args', 'rootUri': 'file:///nowhere/args'},
              {'name': 'flutter', 'rootUri': '../sdk/packages/flutter'},
            ],
          }),
        ),
      );
      app.write('sdk/bin/cache/engine.stamp', utf8.encode('$revision\n'));
      app.write('sdk/bin/cache/engine.realm', utf8.encode('\n'));
      asked = [];
      served = {};
      storage = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => storage.close(force: true));
      storage.listen((request) {
        final path = request.uri.path;
        asked.add(path);
        final bytes = served[path];
        if (bytes == null) {
          request.response.statusCode = 404;
        } else {
          request.response.add(bytes);
        }
        request.response.close();
      });
      app.environment['FLUTTER_STORAGE_BASE_URL'] =
          'http://127.0.0.1:${storage.port}/mirror';
    });

    const path =
        '/mirror/flutter_infra_release/flutter/$revision/'
        'android-arm64-release/symbols.zip';

    test('are downloaded for the engine of the SDK of the app', () async {
      served[path] = zipOf({
        'LICENSE.android_symbols.md': [1],
        'libflutter.so': AppFolder.library(engineId),
      });
      final run = await dryRun();
      expect(run.err, isEmpty);
      expect(run.out, contains('Would upload: libflutter.so arm64 $engineId'));
      expect(asked, [path]);
    });

    test('are downloaded when the ones here are damaged, whatever else in the '
        'download is', () async {
      final symbols = AppFolder.library(engineId);
      final packed = zipOf({
        'arm64-v8a/libflutter.so.sym': symbols,
      }, stored: true);
      app.write('build/native-debug-symbols.zip', packed..[500] ^= 0xff);
      served[path] = zipOf({
        'libflutter.so.sym': symbols,
        'libflutter.so': symbols,
      }, stored: true)..[500] ^= 0xff;
      final run = await dryRun();
      expect(run.err, isEmpty);
      expect(run.out, contains('Would upload: libflutter.so arm64 $engineId'));
    });

    test('come from the realm of a pre-release engine', () async {
      app.write('sdk/bin/cache/engine.realm', utf8.encode('some_realm'));
      await dryRun();
      expect(asked, [path.replaceFirst('/mirror', '/mirror/some_realm')]);
    });

    test('are refused when they are of another engine', () async {
      served[path] = zipOf({'libflutter.so': AppFolder.library('9' * 40)});
      final run = await dryRun();
      expect(run.exitCode, 1);
      expect(run.err, contains('Missing: libflutter.so arm64 $engineId.'));
      expect(run.err, contains('engine $revision are of another binary'));
    });

    test('are downloaded rather than sent without lines', () async {
      app.write(
        '$nativeLibs/libflutter.so',
        AppFolder.library(engineId, 'add-arm64.so.sym'),
      );
      expect((await dryRun()).err, contains('answered 404'));
      served[path] = zipOf({'libflutter.so': AppFolder.library(engineId)});
      expect((await dryRun()).exitCode, 0);
    });

    test('are not downloaded when the build has them', () async {
      app.write('$nativeLibs/libflutter.so', AppFolder.library(engineId));
      expect((await dryRun()).exitCode, 0);
      expect(asked, isEmpty);
    });

    test('are not downloaded over plain http', () async {
      app.environment['FLUTTER_STORAGE_BASE_URL'] = 'http://mirror.example';
      final run = await dryRun();
      expect(run.exitCode, 1);
      expect(run.err, contains('only downloaded over https'));
    });

    test('of iOS are the dSYM of the framework for devices', () async {
      app = AppFolder()
        ..buildIos()
        ..write(
          '.dart_tool/package_config.json',
          app.file('.dart_tool/package_config.json').readAsBytesSync(),
        )
        ..write('sdk/bin/cache/engine.stamp', utf8.encode(revision))
        ..environment['FLUTTER_STORAGE_BASE_URL'] =
            'http://127.0.0.1:${storage.port}'
        ..delete(
          '$archivePath/dSYMs/Flutter.dSYM/Contents/Resources/DWARF/Flutter',
        );
      const dsym =
          'Flutter.xcframework/ios-arm64/dSYMs/Flutter.framework.dSYM/'
          'Contents/Resources/DWARF/Flutter';
      served['/flutter_infra_release/flutter/$revision/ios-release/'
          'artifacts.zip'] = zipOf({
        'Flutter.xcframework/ios-arm64/Flutter.framework/Flutter':
            AppFolder.machO(engineUuid),
        dsym: AppFolder.machO(engineUuid, 'Add.dwarf'),
        // The engine without what an app extension may not use.
        'extension_safe/$dsym': AppFolder.machO('9' * 32, 'Add.dwarf'),
      });
      final run = await dryRun();
      expect(run.err, isEmpty);
      expect(run.out, contains('Would upload: Flutter arm64 $engineUuid'));
    });
  });
}
