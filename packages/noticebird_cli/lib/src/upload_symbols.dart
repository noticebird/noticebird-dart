import 'dart:io';

import 'binary_image.dart';
import 'debug_file_api.dart';
import 'engine_symbols.dart';
import 'failure.dart';
import 'resumable_upload.dart';
import 'shipped_build.dart';
import 'shown_path.dart';
import 'stored_file.dart';
import 'symbol_finder.dart';
import 'symbol_upload.dart';
import 'web.dart';

/// What `upload-symbols` was asked.
final class UploadSymbolsRequest {
  const UploadSymbolsRequest({
    required this.directory,
    required this.environment,
    required this.server,
    this.platforms = const {},
    this.artifacts = const [],
    this.symbols = const [],
    this.accepted = const {},
    this.timeout = const Duration(minutes: 30),
    this.pace = const Pace(),
  });

  /// The app's folder.
  final Directory directory;
  final Map<String, String> environment;

  /// Where the files go; null for a dry run, which sends nothing.
  final ({Uri apiUrl, String key})? server;

  /// The platforms that must have a build; empty for whichever has one.
  final Set<MobilePlatform> platforms;

  /// The apps to judge; empty for those Flutter left in the build folder.
  final List<String> artifacts;

  /// Folders and archives to look for symbols in, besides the build folder.
  final List<String> symbols;

  /// The names of images that may go without symbols.
  final Set<String> accepted;
  final Duration timeout;
  final Pace pace;
}

/// Finds the symbols of every binary in the shipped build, uploads them and
/// waits until they are checked. Whether that succeeded for all of them.
///
/// What is found is uploaded also when something else is missing: it is
/// right whatever the rest does, and the next run, which finds it there, has
/// only the missing file left to do.
Future<bool> uploadSymbols(
  UploadSymbolsRequest request, {
  required void Function(String line) out,
  required void Function(String line) err,
}) async {
  final scratch = Scratch(
    await Directory.systemTemp.createTemp('noticebird-symbols-'),
  );
  final http = HttpClient()..connectionTimeout = requestTimeout;
  try {
    return await _Run(request, scratch, http, out, err).run();
  } finally {
    http.close(force: true);
    await scratch.directory.delete(recursive: true);
  }
}

final class _Run {
  _Run(this._request, this._scratch, this._http, this._out, this._err)
    : _deadline = Deadline(_request.timeout);

  final UploadSymbolsRequest _request;
  final Scratch _scratch;
  final HttpClient _http;
  final void Function(String line) _out;
  final void Function(String line) _err;

  final Deadline _deadline;
  int _missing = 0;

  Future<bool> run() async {
    final builds = await _builds();
    for (final ShippedBuild(:platform, :shown, :app) in builds) {
      _out('${platform.label} ${app.version} (${app.build}): $shown');
    }
    final finder = await SymbolFinder.over(
      _places(),
      directory: _request.directory,
      scratch: _scratch,
    );
    final uploads = [
      ...await _imageSymbols(builds, finder),
      ..._mappings(builds, finder),
    ];
    if (_missing > 0 && builds.length > 1) {
      _err(
        'Is one of the apps above left over from an earlier build? Then name '
        'the ones to judge with --artifact, or run `flutter clean` first.',
      );
    }
    final failed = await _upload(uploads);
    if (_missing + failed == 0) return true;
    final counts = [
      if (_missing > 0) '$_missing missing',
      if (failed > 0) '$failed not uploaded',
    ].join(', ');
    _err('$counts. A crash in such a file will show no function names.');
    return false;
  }

  Future<List<ShippedBuild>> _builds() async {
    final wanted = _request.platforms.isEmpty
        ? MobilePlatform.values
        : _request.platforms;
    final isNamed = _request.artifacts.isNotEmpty;
    final paths = isNamed
        ? [for (final path in _request.artifacts) _resolved(path)]
        : [
            for (final platform in wanted)
              for (final found in ShippedBuild.find(
                _request.directory,
                platform,
              ))
                found.path,
          ];
    final builds = <ShippedBuild>[];
    for (final path in paths) {
      final build = await ShippedBuild.read(
        path,
        directory: _request.directory,
        scratch: _scratch,
      );
      if (!build.isDebug) {
        builds.add(build);
      } else if (isNamed) {
        throw CliFailure(
          '${build.shown} is a debug build: it runs its Dart code from '
          'source and has no symbols to upload.',
        );
      }
    }
    for (final platform in _request.platforms) {
      if (!builds.any((build) => build.platform == platform)) {
        throw CliFailure(
          'There is no release build for ${platform.label} here. '
          '${_howToBuild(platform)}',
        );
      }
    }
    if (builds.isEmpty) {
      throw const CliFailure(
        'There is no release build here. Run this in the folder of the app, '
        'after `flutter build ipa` or `flutter build appbundle`, or name the '
        'app with --artifact.',
      );
    }
    return builds;
  }

  static String _howToBuild(MobilePlatform platform) =>
      'Run `flutter build ${switch (platform) {
        MobilePlatform.ios => 'ipa',
        MobilePlatform.android => 'appbundle',
      }}` first, or name the app with --artifact.';

  /// The build folder, the artifacts named (an `.xcarchive` and an `.aab`
  /// hold symbols themselves) and the places named.
  Set<String> _places() {
    final build = '${_request.directory.path}/build';
    final named = {for (final path in _request.symbols) _resolved(path)};
    for (final path in named) {
      if (FileSystemEntity.typeSync(path) == FileSystemEntityType.notFound) {
        throw CliFailure('There is no ${shownPath(path, _request.directory)}.');
      }
    }
    return {
      if (Directory(build).existsSync()) build,
      for (final path in _request.artifacts) _resolved(path),
      ...named,
    };
  }

  String _resolved(String path) =>
      File(path).isAbsolute ? path : '${_request.directory.path}/$path';

  /// The symbols of every image of [builds]; what is missing is reported.
  Future<List<SymbolUpload>> _imageSymbols(
    List<ShippedBuild> builds,
    SymbolFinder finder,
  ) async {
    final engine = EngineSymbols(
      directory: _request.directory,
      environment: _request.environment,
      http: _http,
      deadline: _deadline,
      scratch: _scratch,
      out: _out,
    );
    // An image is the same in the archive and the `.ipa`, in the bundle and
    // the APK; without a key it is one of its own.
    final images = <Object, ({ShippedImage image, Set<AppBuild> builds})>{};
    for (final build in builds) {
      for (final image in build.images) {
        (images[image.binary?.key ?? image] ??= (
          image: image,
          builds: {},
        )).builds.add(build.app);
      }
    }
    final uploads = <SymbolUpload>[];
    final used = <String>{};
    for (final (:image, :builds) in images.values) {
      final label = _labelOf(image);
      var (best: symbols, :failure) = await finder.symbolsOf(image);
      // Flutter publishes the engine's symbols with their lines, so names
      // alone are not taken for it.
      if (image.isEngine &&
          image.binary?.key != null &&
          symbols?.detail != SymbolDetail.lines) {
        try {
          symbols = await engine.symbolsOf(image);
        } on CliFailure catch (unavailable) {
          symbols = null;
          failure = unavailable;
        }
      }
      if (symbols != null) {
        if (failure != null && symbols.detail != SymbolDetail.lines) {
          _err('Names without lines: $label. ${_sentence(failure.message)}');
        }
        uploads.add(
          SymbolUpload(
            label: symbols.detail == SymbolDetail.lines
                ? label
                : '$label, names without lines',
            name: image.name,
            key: image.binary?.key,
            file: symbols.file,
            builds: builds,
          ),
        );
      } else if (_request.accepted.contains(image.name)) {
        used.add(image.name);
        _out('Accepted without symbols: $label');
      } else {
        _missing++;
        _err(
          'Missing: $label. ${_sentence(failure?.message ?? _remedy(image))}',
        );
      }
    }
    for (final name in _request.accepted.difference(used)) {
      _out('Not needed: --accept-missing $name');
    }
    return uploads;
  }

  static String _labelOf(ShippedImage image) {
    final ShippedImage(:name, :binary) = image;
    if (binary == null) return '$name, which cannot be read';
    return '$name ${binary.arch?.wireName ?? 'of an unknown architecture'} '
        '${binary.debugId ?? 'without a debug id'}';
  }

  static String _sentence(String text) =>
      text.replaceRange(0, 1, text[0].toUpperCase());

  /// What makes the symbols of [image] turn up.
  static String _remedy(ShippedImage image) {
    final binary = image.binary;
    if (binary == null) {
      return 'It is damaged, or of a kind this command does not know, so its '
          'debug id is unknown: build the app again. If its maker ships it so, '
          'accept that with --accept-missing ${image.name}.';
    }
    final isApple = binary.format == BinaryFormat.machO;
    final accept =
        'If its maker has no symbols for it, accept that with '
        '--accept-missing ${image.name}.';
    if (binary.key == null) {
      return 'No report can name it. '
          '${isApple ? '' : 'Link it with -Wl,--build-id=sha1. '}$accept';
    }
    if (image.isDart) {
      final flag = isApple
          ? ''
          : ' Flutter before 3.42 only puts them there with '
                '--extra-gen-snapshot-options=--no-strip.';
      return 'Keep the build folder until this command has run: Flutter puts '
          'the symbols of the Dart code there.$flag If the app is built with '
          '--split-debug-info, name that folder with --symbols.';
    }
    return isApple
        ? 'Build it with the Release setting Debug Information Format '
              '(DEBUG_INFORMATION_FORMAT) at "DWARF with dSYM File". $accept'
        : 'Keep the build folder until this command has run: Gradle puts the '
              'library with its symbols there. $accept';
  }

  List<SymbolUpload> _mappings(List<ShippedBuild> builds, SymbolFinder finder) {
    final wanted = <String, Set<AppBuild>>{};
    for (final build in builds) {
      for (final id in build.mappingIds) {
        (wanted[id] ??= {}).add(build.app);
      }
    }
    final uploads = <SymbolUpload>[];
    wanted.forEach((id, builds) {
      final label = 'R8 mapping $id';
      if (finder.mapping(id) case final mapping?) {
        uploads.add(
          SymbolUpload(
            label: label,
            name: 'mapping.txt',
            key: null,
            file: mapping.file,
            builds: builds,
          ),
        );
      } else {
        _missing++;
        _err(
          'Missing: $label. This build was minified: keep '
          'build/app/outputs/mapping until this command has run, or name the '
          'folder of its mapping.txt with --symbols.',
        );
      }
    });
    return uploads;
  }

  /// How many of [uploads] failed.
  Future<int> _upload(List<SymbolUpload> uploads) async {
    final server = _request.server;
    if (server == null) {
      for (final file in uploads) {
        _out('Would upload: ${file.label}');
      }
      return 0;
    }
    var failed = 0;
    await SymbolUploader(
      api: DebugFileApi(
        apiUrl: server.apiUrl,
        key: server.key,
        http: _http,
        deadline: _deadline,
        pace: _request.pace,
      ),
      upload: ResumableUpload(
        http: _http,
        deadline: _deadline,
        pace: _request.pace,
      ),
      deadline: _deadline,
      pace: _request.pace,
      scratch: _scratch,
    ).run(
      uploads,
      settled: (file, {required uploaded, required failure}) {
        if (failure != null) {
          failed++;
          _err('Not uploaded: ${file.label}. ${_sentence(failure.message)}');
        } else {
          _out('${uploaded ? 'Uploaded' : 'Already there'}: ${file.label}');
        }
      },
    );
    return failed;
  }
}
