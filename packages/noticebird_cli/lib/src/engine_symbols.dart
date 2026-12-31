import 'dart:convert';
import 'dart:io';

import 'package:noticebird/noticebird.dart';

import 'binary_image.dart';
import 'failure.dart';
import 'shipped_build.dart';
import 'stored_file.dart';
import 'symbol_finder.dart';
import 'web.dart';
import 'zip_archive.dart';

/// The symbols of Flutter's engine as Flutter publishes them, for a build
/// that did not keep its own. They come from where Flutter itself takes the
/// engine, for the engine of the Flutter SDK the app resolves its packages
/// with. That SDK is only where to look: the debug id of what is downloaded
/// decides whether it is the engine the app ships.
final class EngineSymbols {
  EngineSymbols({
    required Directory directory,
    required Map<String, String> environment,
    required HttpClient http,
    required Deadline deadline,
    required Scratch scratch,
    required void Function(String line) out,
  }) : _directory = directory,
       _environment = environment,
       _http = http,
       _deadline = deadline,
       _scratch = scratch,
       _out = out;

  final Directory _directory;
  final Map<String, String> _environment;
  final HttpClient _http;
  final Deadline _deadline;
  final Scratch _scratch;
  final void Function(String line) _out;
  final Map<String, Future<ZipArchive>> _downloads = {};

  /// Five times what the largest one, the iOS engine's, is today.
  static const _maxBytes = 700 * 1024 * 1024;
  static const _answerTimeout = Duration(seconds: 30);
  static const _maxRedirects = 5;

  /// The symbols of [image], an engine. Throws a [CliFailure] that says why
  /// there are none.
  Future<SymbolFile> symbolsOf(ShippedImage image) async {
    final artifact = switch ((image.binary?.format, image.binary?.arch)) {
      (BinaryFormat.machO, NativeArch.arm64) => 'ios-release/artifacts.zip',
      (BinaryFormat.elf, NativeArch.arm64) =>
        'android-arm64-release/symbols.zip',
      (BinaryFormat.elf, NativeArch.armv7) => 'android-arm-release/symbols.zip',
      (BinaryFormat.elf, NativeArch.x86_64) =>
        'android-x64-release/symbols.zip',
      _ => throw const CliFailure(
        'Flutter publishes no release engine for this architecture.',
      ),
    };
    final engine = _engine();
    final archive = await (_downloads[artifact] ??= _download(
      '${engine.base}/flutter_infra_release/flutter/${engine.revision}/'
      '$artifact',
      artifact,
    ));
    final (:found, :failure) = await symbolsIn(archive, image.name, _scratch);
    for (final (key, symbols) in found) {
      if (key == image.binary?.key) return symbols;
    }
    if (failure != null) throw failure;
    throw CliFailure(
      'the symbols of engine ${engine.revision} are of another binary. Run '
      'this command with the Flutter SDK that made the build, a release one.',
    );
  }

  /// The engine of the SDK the app's package configuration names.
  ({String revision, String base}) _engine() {
    final cache = Directory.fromUri(_flutterRoot().resolve('bin/cache/'));
    String read(String name) {
      final file = File('${cache.path}/$name');
      return file.existsSync() ? file.readAsStringSync().trim() : '';
    }

    final revision = read('engine.stamp');
    if (!RegExp(r'^[0-9a-f]{40}$').hasMatch(revision)) {
      throw const CliFailure(
        'the Flutter SDK of this app names no engine revision. Run a Flutter '
        'command with it first.',
      );
    }
    // As Flutter's own cache puts it together: a pre-release engine lies in
    // a realm of its own.
    final realm = read('engine.realm');
    final storage =
        _environment['FLUTTER_STORAGE_BASE_URL'] ??
        'https://storage.googleapis.com';
    return (
      revision: revision,
      base: realm.isEmpty ? storage : '$storage/$realm',
    );
  }

  /// The SDK of the app's `flutter` package. In a pub workspace the
  /// configuration that names it lies above the app's folder.
  Uri _flutterRoot() {
    for (var above = _directory.absolute; ; above = above.parent) {
      final config = File('${above.path}/.dart_tool/package_config.json');
      if (config.existsSync()) {
        final package = _flutterPackageIn(config.readAsStringSync());
        if (package == null) break;
        // <sdk>/packages/flutter
        final folder = package.endsWith('/') ? package : '$package/';
        return config.uri.resolve(folder).resolve('../../');
      }
      if (above.path == above.parent.path) break;
    }
    throw const CliFailure(
      'no Flutter SDK is known here. Run this command in the folder of the '
      'app, after `flutter pub get`.',
    );
  }

  static String? _flutterPackageIn(String configuration) {
    try {
      if (jsonDecode(configuration) case {
        'packages': final List<Object?> packages,
      }) {
        for (final package in packages) {
          if (package case {'name': 'flutter', 'rootUri': final String root}) {
            return root;
          }
        }
      }
    } on FormatException {
      // As without one.
    }
    return null;
  }

  Future<ZipArchive> _download(String url, String artifact) async {
    final uri = Uri.tryParse(url);
    if (uri == null) throw _notHttps;
    _out('Downloading the symbols of the Flutter engine ($artifact).');
    final target = _scratch.newFile();
    try {
      await _deadline.within(_deadline.limit, () => _fetch(uri, target));
    } on Object catch (error) {
      if (!isConnectionFailure(error)) rethrow;
      throw const CliFailure(
        'the download of the engine symbols broke off. Run the command again.',
      );
    }
    return ZipArchive.open(target, shown: 'the Flutter engine');
  }

  Future<void> _fetch(Uri uri, File target) async {
    var from = uri;
    for (var redirects = 0; redirects <= _maxRedirects; redirects++) {
      if (!isPrivateRoute(from)) throw _notHttps;
      final request = await _http.getUrl(from)
        ..followRedirects = false;
      final response = await request.close().timeout(_answerTimeout);
      if (response.isRedirect) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>();
        from = from.resolve(location ?? '');
        continue;
      }
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw CliFailure(
          'the server of the Flutter engine answered ${response.statusCode} '
          'for its symbols.',
        );
      }
      final out = await target.open(mode: FileMode.write);
      try {
        var bytes = 0;
        await for (final chunk in response) {
          bytes += chunk.length;
          if (bytes > _maxBytes) {
            throw const CliFailure(
              'the engine symbols are larger than they can be.',
            );
          }
          await out.writeFrom(chunk);
        }
      } finally {
        await out.close();
      }
      return;
    }
    throw const CliFailure('the engine symbols are redirected without end.');
  }

  static const _notHttps = CliFailure(
    'the engine symbols are only downloaded over https '
    '(FLUTTER_STORAGE_BASE_URL).',
  );
}
