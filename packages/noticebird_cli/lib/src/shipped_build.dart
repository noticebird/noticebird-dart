import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:noticebird/noticebird.dart';

import 'android_manifest.dart';
import 'binary_image.dart';
import 'failure.dart';
import 'property_list.dart';
import 'shown_path.dart';
import 'stored_file.dart';
import 'zip_archive.dart';

enum MobilePlatform {
  ios('iOS'),
  android('Android');

  const MobilePlatform(this.label);

  final String label;
}

/// A build as its events name it: `app.version` and `app.build`.
typedef AppBuild = ({String version, String build});

/// One binary in a shipped app, one architecture of it.
final class ShippedImage {
  const ShippedImage({required this.name, required this.binary});

  /// The binary's file name, as a crash report gives it.
  final String name;

  /// Null when it cannot be read, so that nothing is known of it but its
  /// [name].
  final BinaryImage? binary;

  /// Flutter's engine, whose symbols Flutter publishes.
  bool get isEngine => name == 'Flutter' || name == 'libflutter.so';

  /// The app's own Dart code.
  bool get isDart => name == 'App' || name == 'libapp.so';
}

/// What an app is shipped as (`.xcarchive`, `.ipa`, `.app`, `.aab` or
/// `.apk`), read for what a crash report of it can name. This, and not the
/// symbol files that happen to lie around, says which symbols are needed.
final class ShippedBuild {
  const ShippedBuild._({
    required this.shown,
    required this.platform,
    required this.app,
    required this.isDebug,
    required this.images,
    required this.mappingIds,
  });

  /// How the artifact is named in the output.
  final String shown;
  final MobilePlatform platform;
  final AppBuild app;

  /// Whether it runs its Dart code from source, as only a debug build does.
  final bool isDebug;
  final List<ShippedImage> images;

  /// The ids of the R8 mappings its code was minified with: none for a build
  /// that was not.
  final Set<String> mappingIds;

  /// The artifacts Flutter leaves in [directory], the app's folder. An iOS
  /// archive goes before the `.ipa` exported from it, and either before the
  /// `.app` of `flutter build ios`.
  static List<FileSystemEntity> find(
    Directory directory,
    MobilePlatform platform,
  ) {
    List<FileSystemEntity> within(String folder, String extension) {
      final parent = Directory('${directory.path}/$folder');
      if (!parent.existsSync()) return const [];
      return [
        for (final entity in parent.listSync(followLinks: false))
          if (entity.path.endsWith(extension)) entity,
      ]..sort((a, b) => a.path.compareTo(b.path));
    }

    switch (platform) {
      case MobilePlatform.ios:
        return [
          within('build/ios/archive', '.xcarchive'),
          within('build/ios/ipa', '.ipa'),
          within('build/ios/iphoneos', '.app'),
        ].firstWhere((found) => found.isNotEmpty, orElse: () => const []);
      case MobilePlatform.android:
        const bundles = 'build/app/outputs/bundle';
        final variants = Directory('${directory.path}/$bundles');
        return [
          if (variants.existsSync())
            for (final variant in variants.listSync(followLinks: false))
              ...within('$bundles/${lastPart(variant.path)}', '.aab'),
          ...within('build/app/outputs/flutter-apk', '.apk'),
        ];
    }
  }

  /// Reads the artifact at [path]. Throws a [CliFailure] for one that is no
  /// app, or whose version its events could not name.
  static Future<ShippedBuild> read(
    String path, {
    required Directory directory,
    required Scratch scratch,
  }) async {
    final shown = shownPath(path, directory);
    final isFolder = FileSystemEntity.isDirectorySync(path);
    if (!isFolder && !FileSystemEntity.isFileSync(path)) {
      throw CliFailure('There is no $shown.');
    }
    final files = isFolder
        ? await filesBelow(Directory(path))
        : (await ZipArchive.open(File(path), shown: shown)).files;
    final byPath = {for (final file in files) file.path: file};
    final reader = _ArtifactReader(shown, files, scratch);
    // An `.xcarchive` has an Info.plist of its own beside the app's, which
    // lies deeper.
    StoredFile? infoPlist;
    for (final file in files) {
      if (_infoPlist.hasMatch(file.path) &&
          file.path.length > (infoPlist?.path.length ?? 0)) {
        infoPlist = file;
      }
    }
    if (infoPlist != null) return reader.ios(infoPlist);
    if (byPath['base/manifest/AndroidManifest.xml'] case final manifest?) {
      return reader.android(manifest, versionInBundle);
    }
    if (byPath['AndroidManifest.xml'] case final manifest?) {
      return reader.android(manifest, versionInApk);
    }
    throw CliFailure(
      '$shown holds no app: name an .xcarchive, .ipa, .app, .aab or .apk.',
    );
  }

  /// An app's own `Info.plist`: in an archive, in an `.ipa`, or in the app
  /// itself.
  static final _infoPlist = RegExp(
    r'^((?:Products/Applications/[^/]+\.app/|Payload/[^/]+\.app/)?)'
    r'Info\.plist$',
  );
}

final class _ArtifactReader {
  _ArtifactReader(this._shown, this._files, this._scratch);

  final String _shown;
  final List<StoredFile> _files;
  final Scratch _scratch;

  Future<ShippedBuild> ios(StoredFile infoPlist) async {
    final appFolder = ShippedBuild._infoPlist.firstMatch(infoPlist.path)![1]!;
    final Map<String, String> info;
    try {
      info = propertyListTexts(await _bytes(infoPlist));
    } on FormatException catch (error) {
      throw CliFailure('The Info.plist of $_shown is ${error.message}.');
    }
    final inApp = _files.where((file) => file.path.startsWith(appFolder));
    return ShippedBuild._(
      shown: _shown,
      platform: MobilePlatform.ios,
      app: _app(info['CFBundleShortVersionString'], info['CFBundleVersion']),
      isDebug: _isDebug,
      images: await _images([
        for (final file in inApp)
          // A watch app runs on the watch: no report of it comes from here.
          if (!file.path.startsWith('${appFolder}Watch/')) file,
      ]),
      mappingIds: const {},
    );
  }

  Future<ShippedBuild> android(
    StoredFile manifest,
    ManifestVersion Function(Uint8List bytes) versionIn,
  ) async {
    final ManifestVersion version;
    try {
      version = versionIn(await _bytes(manifest));
    } on FormatException catch (error) {
      throw CliFailure('The manifest of $_shown is ${error.message}.');
    }
    return ShippedBuild._(
      shown: _shown,
      platform: MobilePlatform.android,
      app: _app(version.name, version.code),
      isDebug: _isDebug,
      images: await _images([
        for (final file in _files)
          if (_nativeLibrary.hasMatch(file.path)) file,
      ]),
      mappingIds: {
        for (final file in _files)
          if (_dexFile.hasMatch(file.path)) ...await _mappingIds(file),
      },
    );
  }

  /// In an APK (`lib/arm64-v8a/`) and in each module of a bundle
  /// (`base/lib/arm64-v8a/`).
  static final _nativeLibrary = RegExp(r'^(?:[^/]+/)?lib/[^/]+/[^/]+\.so$');
  static final _dexFile = RegExp(r'^(?:[^/]+/dex/)?classes\d*\.dex$');

  bool get _isDebug => _files.any(
    (file) => file.path.endsWith('flutter_assets/kernel_blob.bin'),
  );

  /// What the SDK sends for a build: what the platform reports, as
  /// `package_info_plus` reads it, without the space around it.
  AppBuild _app(String? version, String? build) {
    final app = AppMetadata(
      name: 'app',
      version: version?.trim() ?? '',
      build: build?.trim() ?? '',
      release: 'app',
    );
    if (app.version.isEmpty || app.build.isEmpty || !_isTaken(app)) {
      throw CliFailure(
        '$_shown has no version and build its reports could name '
        '(version "${app.version}", build "${app.build}").',
      );
    }
    return (version: app.version, build: app.build);
  }

  static bool _isTaken(AppMetadata app) {
    try {
      app.check();
      return true;
    } on ProtocolException {
      return false;
    }
  }

  Future<List<ShippedImage>> _images(List<StoredFile> files) async => [
    for (final file in files)
      for (final binary in await _binaries(file))
        ShippedImage(name: file.name, binary: binary),
  ];

  /// The images in [file], as [BinaryImage.read] answers them. A file that
  /// cannot be opened, or taken out of the archive, may be a binary, so it is
  /// one that cannot be read.
  Future<List<BinaryImage?>> _binaries(StoredFile file) async {
    final Uint8List head;
    try {
      head = await file.head(BinaryImage.headBytes);
    } on FileSystemException {
      return const [null];
    } on CliFailure {
      return const [null];
    }
    if (!BinaryImage.startsBinary(head)) return const [];
    try {
      return BinaryImage.read(await file.onDisk(_scratch));
    } on CliFailure {
      return const [null];
    }
  }

  /// R8 signs the code it writes with a line of JSON that names the mapping
  /// it wrote. A library that went through R8 on its own leaves its line
  /// too, without a mapping: the app's build did not minify.
  Future<Set<String>> _mappingIds(StoredFile dex) async {
    final code = latin1.decode(await _bytes(dex));
    return {
      for (final line in _r8Line.allMatches(code))
        if (_mappingIdIn(line[1]!) case final id?) id,
    };
  }

  static final _r8Line = RegExp(r'~~R8(\{[^\u0000]*\})');

  static String? _mappingIdIn(String json) {
    try {
      return switch (jsonDecode(json)) {
        {'pg-map-id': final String id} => id,
        _ => null,
      };
    } on FormatException {
      return null;
    }
  }

  static Future<Uint8List> _bytes(StoredFile file) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in file.read()) {
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }
}
