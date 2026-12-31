import 'dart:io';

import 'package:noticebird_cli/src/debug_file_api.dart';
import 'package:noticebird_cli/src/upload_symbols.dart';
import 'package:noticebird_cli/src/zip_archive.dart';
import 'package:test/test.dart';

import 'support/app_folder.dart';
import 'support/fake_noticebird.dart';
import 'support/fixtures.dart';

void main() {
  late FakeNoticebird server;
  late AppFolder app;

  setUp(() async {
    server = await FakeNoticebird.start();
    app = AppFolder()
      ..buildAndroid()
      ..environment['NOTICEBIRD_UPLOAD_KEY'] = FakeNoticebird.key;
  });

  Future<Run> upload([List<String> options = const []]) =>
      app.uploadSymbols(['--api-url', '${server.url}', ...options]);

  test('every file ends up ready, declared as what it is', () async {
    app.buildAndroid(dex: 'classes-minified.dex');
    app.write(
      'build/app/outputs/mapping/release/mapping.txt',
      fixture('mapping.txt'),
    );
    app.buildIos();
    final run = await upload();
    expect(run.err, isEmpty);
    expect(run.exitCode, 0);
    expect(server.files.map((file) => file.status).toSet(), {'ready'});
    expect(
      server.files.map(
        (file) => (
          file.declaration['kind'],
          file.declaration['debugId'],
          file.declaration['arch'],
        ),
      ),
      unorderedEquals([
        ('elf_symbols', elfArm64Id, 'arm64'),
        ('elf_symbols', engineId, 'arm64'),
        ('elf_symbols', pluginId, 'arm64'),
        ('proguard_mapping', null, null),
        ('dsym', machOArm64Id, 'arm64'),
        ('dsym', appUuid, 'arm64'),
        ('dsym', engineUuid, 'arm64'),
      ]),
    );
    for (final file in server.files) {
      expect(file.builds, [
        {'version': '1.4.0', 'build': '57'},
      ]);
    }
    expect(run.out, contains('Uploaded: libapp.so arm64 $elfArm64Id'));
  });

  test('an archive holds the one file, as it was', () async {
    await upload();
    final file = app.file('uploaded.zip')
      ..writeAsBytesSync(server.fileOf(elfArm64Id).object!);
    final archive = await ZipArchive.open(file, shown: 'it');
    final bytes = [
      await for (final chunk in archive.files.single.read()) ...chunk,
    ];
    expect(archive.files.single.path, 'libapp.so');
    expect(bytes, fixture('add-arm64.so'));
  });

  test('what the server has is not sent again', () async {
    await upload();
    server.requests.clear();
    final run = await upload();
    expect(run.exitCode, 0);
    expect(run.out, contains('Already there: libapp.so arm64 $elfArm64Id'));
    expect(run.out, isNot(contains('Uploaded')));
    expect(server.requests.toSet(), {'POST /v#/debug-files'});
  });

  test('a file of two builds is noted for each of them', () async {
    // As with --split-per-abi, where each app has a number of its own.
    app.write(
      apkPath,
      zipOf({
        'AndroidManifest.xml': apkManifest(
          versionName: '1.4.0',
          versionCode: 2057,
        ),
        'lib/arm64-v8a/libapp.so': fixture('add-arm64.so.stripped'),
      }),
    );
    expect((await upload()).exitCode, 0);
    expect(
      server.fileOf(elfArm64Id).builds.map((build) => build['build']),
      unorderedEquals(['57', '2057']),
    );
    expect(server.fileOf(engineId).builds.map((build) => build['build']), [
      '57',
    ]);
  });

  test('what is there is uploaded when another file is missing, and the '
      'command fails', () async {
    app.delete('$nativeLibs/libplugin.so');
    final run = await upload();
    expect(run.exitCode, 1);
    expect(run.err, contains('Missing: libplugin.so'));
    expect(server.fileOf(elfArm64Id).status, 'ready');
    expect(server.files, hasLength(2));
  });

  group('an upload', () {
    for (final (keeps, goesOnAt) in [(false, 512), (true, 768)]) {
      test('goes on after the connection broke at what the store has '
          '($goesOnAt)', () async {
        server
          ..breaksAt[pluginId] = {512}
          ..keepsPartOfChunk = keeps;
        final run = await upload();
        expect(run.err, isEmpty);
        expect(run.exitCode, 0);
        expect(server.fileOf(pluginId).status, 'ready');
        expect(server.chunkOffsets[pluginId]!.take(3), [0, 512, goesOnAt]);
        expect(
          server.requests.where((request) => request == 'POST /store/sign'),
          hasLength(3),
        );
      });
    }

    test('that never gets further is given up', () async {
      server.alwaysBreaks = true;
      final run = await upload().timeout(const Duration(seconds: 20));
      expect(run.exitCode, 1);
      expect(run.err, contains('Its upload kept breaking off.'));
    });

    test('that is larger than the store takes says so, once, and the others '
        'go up', () async {
      server.tooLarge.add(pluginId);
      final run = await upload();
      expect(run.exitCode, 1);
      expect(run.err, contains('t is larger than the file store takes.'));
      expect(server.chunkOffsets.keys, isNot(contains(pluginId)));
      expect(server.fileOf(elfArm64Id).status, 'ready');
    });

    test('is not sent to another server than the API named', () async {
      server.uploadLocation = Uri.parse('http://127.0.0.1:1/store/sign/0');
      final run = await upload();
      expect(run.exitCode, 1);
      expect(run.err, contains('does not trust'));
      expect(server.chunkOffsets, isEmpty);
    });
  });

  group('the server', () {
    test('says when to come back, and is asked again then', () async {
      server.answers.add((
        status: 429,
        headers: {'retry-after': '1'},
        error: 'rate_limited',
      ));
      final elapsed = Stopwatch()..start();
      expect((await upload()).exitCode, 0);
      expect(elapsed.elapsed, greaterThan(const Duration(seconds: 1)));
    });

    test('that says to come back after the deadline is not waited '
        'for', () async {
      server.answers.addAll([
        for (var i = 0; i < 3; i++)
          (
            status: 429,
            headers: {'retry-after': '3600'},
            error: 'rate_limited',
          ),
      ]);
      final elapsed = Stopwatch()..start();
      final run = await upload(['--timeout', '1']);
      expect(run.exitCode, 1);
      expect(run.err, contains('may take (1 min) is over'));
      expect(elapsed.elapsed, lessThan(const Duration(seconds: 20)));
    });

    test('is asked again when it is away for a moment or has too many '
        'files', () async {
      server.answers.addAll([
        (status: 503, headers: {}, error: 'storage_unavailable'),
        (status: 409, headers: {}, error: 'too_many_unfinished'),
        (status: 500, headers: {}, error: 'internal_error'),
      ]);
      expect((await upload()).exitCode, 0);
    });

    test('that keeps failing is given up', () async {
      server.answers.addAll(
        List.filled(100, (
          status: 503,
          headers: const {},
          error: 'storage_unavailable',
        )),
      );
      final run = await upload();
      expect(run.exitCode, 1);
      expect(run.err, contains('answered 503 (storage_unavailable)'));
    });

    test('that cannot be reached is named', () async {
      final run = await app.uploadSymbols(['--api-url', 'http://127.0.0.1:1']);
      expect(run.exitCode, 1);
      expect(run.err, contains('127.0.0.1 cannot be reached.'));
    });

    test('that does not know the key ends the command at once', () async {
      app.environment['NOTICEBIRD_UPLOAD_KEY'] = 'noticebird_sk_another';
      final run = await upload();
      expect(run.exitCode, 1);
      expect(run.err, contains('does not know this upload key'));
      expect('Noticebird'.allMatches(run.err), hasLength(1));
    });

    test('that rejects a file gives the reason in words', () async {
      server.rejections[pluginId] = ['quota_exceeded'];
      final run = await upload();
      expect(run.exitCode, 1);
      expect(
        run.err,
        contains('Not uploaded: libplugin.so arm64 $pluginId. The project'),
      );
      expect(run.out, contains('Uploaded: libapp.so'));
      expect(server.fileOf(pluginId).status, 'rejected');
    });

    test('that found the upload damaged gets it again', () async {
      server.rejections[pluginId] = ['checksum_mismatch'];
      final run = await upload();
      expect(run.err, isEmpty);
      expect(run.exitCode, 0);
      expect(server.fileOf(pluginId).status, 'ready');
    });

    test('that finds it damaged every time is believed', () async {
      server.rejections[pluginId] = [
        for (var i = 0; i < 10; i++) 'checksum_mismatch',
      ];
      final run = await upload();
      expect(run.exitCode, 1);
      expect(run.err, contains('It did not arrive the way it was sent.'));
      expect(server.rejections[pluginId], hasLength(7));
    });

    test('that lost a file gets it again', () async {
      server.losesNextFile = true;
      final run = await upload();
      expect(run.exitCode, 0);
      expect(server.files, hasLength(3));
    });

    test('that has not checked a file by the deadline fails the '
        'command', () async {
      server.looksUntilChecked = 1 << 30;
      final err = <String>[];
      final elapsed = Stopwatch()..start();
      final succeeded = await uploadSymbols(
        UploadSymbolsRequest(
          directory: app.directory,
          environment: const {},
          server: (apiUrl: server.url, key: FakeNoticebird.key),
          timeout: const Duration(seconds: 2),
          pace: const Pace(poll: Duration(milliseconds: 20)),
        ),
        out: (_) {},
        err: err.add,
      );
      expect(succeeded, isFalse);
      expect(err.first, contains('may take (2 s) is over'));
      expect(elapsed.elapsed, lessThan(const Duration(seconds: 10)));
    });

    test('never has more than a third of the files it allows on their '
        'way', () async {
      const count = 40;
      String id(int index) => index.toRadixString(16).padLeft(40, 'a');
      app.write(
        bundlePath,
        zipOf({
          'base/manifest/AndroidManifest.xml': bundleManifest(
            versionName: '1.4.0',
            versionCode: '57',
          ),
          for (var index = 0; index < count; index++)
            'base/lib/arm64-v8a/lib$index.so': AppFolder.library(
              id(index),
              'add-arm64.so.stripped',
            ),
        }),
      );
      for (var index = 0; index < count; index++) {
        app.write('$nativeLibs/lib$index.so', AppFolder.library(id(index)));
      }
      server.looksUntilChecked = 5;
      expect((await upload()).exitCode, 0);
      expect(server.files, hasLength(count));
      expect(server.mostUnfinished, lessThanOrEqualTo(16));
    });
  });

  test('nothing printed holds the key, the token or a path outside the '
      'app', () async {
    server
      ..rejections[pluginId] = ['wrong_format']
      ..breaksAt[elfArm64Id] = {0};
    app.delete('$nativeLibs/libflutter.so');
    final run = await upload(['--artifact', app.file(bundlePath).path]);
    final printed = '${run.out}\n${run.err}';
    expect(printed, contains(bundlePath));
    expect(printed, isNot(contains(FakeNoticebird.key)));
    expect(printed, isNot(contains('signed.upload.token')));
    expect(printed, isNot(contains(app.directory.path)));
    expect(printed, isNot(contains(Directory.systemTemp.path)));
  });
}
