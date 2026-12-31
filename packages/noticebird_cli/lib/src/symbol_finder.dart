import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'binary_image.dart';
import 'failure.dart';
import 'shipped_build.dart';
import 'shown_path.dart';
import 'stored_file.dart';
import 'zip_archive.dart';

/// A file with the symbols of one shipped image.
typedef SymbolFile = ({File file, SymbolDetail detail, String shown});

/// Finds, in the folders of a build, the file that belongs to an image or a
/// mapping id. Where a build puts such files changes with every Gradle and
/// Xcode release, and the folder keeps those of earlier builds, so a file is
/// taken for what its bytes say and never for its name or place.
final class SymbolFinder {
  SymbolFinder._(this._directory, this._scratch);

  final Directory _directory;
  final Scratch _scratch;
  final Map<ImageKey, SymbolFile> _symbols = {};
  final Map<String, SymbolFile> _mappings = {};
  final List<ZipArchive> _archives = [];

  /// Looks through [places], folders and files.
  static Future<SymbolFinder> over(
    Iterable<String> places, {
    required Directory directory,
    required Scratch scratch,
  }) async {
    final finder = SymbolFinder._(directory, scratch);
    for (final place in places) {
      final files = FileSystemEntity.isDirectorySync(place)
          ? await filesBelow(Directory(place))
          : [FileOnDisk(File(place), lastPart(place))];
      for (final file in files.cast<FileOnDisk>()) {
        await finder._add(file);
      }
    }
    return finder;
  }

  static const _mappingStart = '# compiler: R8';
  static const _headBytes = 64;

  Future<void> _add(FileOnDisk stored) async {
    final Uint8List head;
    try {
      head = await stored.head(_headBytes);
    } on FileSystemException {
      // Not readable for whoever runs the command: it cannot be sent either.
      return;
    }
    final shown = shownPath(stored.file.path, _directory);
    if (BinaryImage.startsBinary(head)) {
      for (final image in BinaryImage.read(stored.file)) {
        final key = image.key;
        if (key != null && image.symbols != SymbolDetail.none) {
          _keep(key, (file: stored.file, detail: image.symbols, shown: shown));
        }
      }
    } else if (_isMapping(head)) {
      await _keepMapping(stored, shown);
    } else if (_archive.hasMatch(stored.name) && _isZip(head)) {
      final ZipArchive archive;
      try {
        archive = await ZipArchive.open(stored.file, shown: shown);
      } on CliFailure {
        // Some other tool's archive; symbols it would have held are missed
        // by the image they belong to.
        return;
      }
      _archives.add(archive);
      for (final entry in archive.files) {
        if (_archivedMapping.hasMatch(entry.path)) {
          if (_isMapping(await entry.head(_headBytes))) {
            await _keepMapping(entry, '$shown (${entry.name})');
          }
        }
      }
    }
  }

  /// Archives that hold symbols: Gradle's `native-debug-symbols.zip`, an app
  /// bundle, a packed dSYM.
  static final _archive = RegExp(r'\.(?:zip|aab)$');
  static final _archivedMapping = RegExp(
    r'(?:^|/)(?:proguard\.map|mapping\.txt)$',
  );

  static bool _isMapping(Uint8List head) =>
      ascii.decode(head, allowInvalid: true).startsWith(_mappingStart);

  static bool _isZip(Uint8List head) =>
      head.length >= 4 && ByteData.sublistView(head).getUint32(0) == 0x504b0304;

  void _keep(ImageKey key, SymbolFile found) {
    final kept = _symbols[key];
    if (kept == null || found.detail.index > kept.detail.index) {
      _symbols[key] = found;
    }
  }

  /// The id stands among the comments a mapping starts with.
  static final _mappingId = RegExp(r'^# pg_map_id: (\S+)$', multiLine: true);
  static const _mappingHeadBytes = 4096;

  Future<void> _keepMapping(StoredFile mapping, String shown) async {
    final head = latin1.decode(await mapping.head(_mappingHeadBytes));
    final id = _mappingId.firstMatch(head)?[1];
    if (id == null || _mappings.containsKey(id)) return;
    _mappings[id] = (
      file: await mapping.onDisk(_scratch),
      detail: SymbolDetail.names,
      shown: shown,
    );
  }

  /// The R8 mapping with this id, or null.
  SymbolFile? mapping(String id) => _mappings[id];

  /// The best symbols of [image] there are, or null: a file on its own
  /// before one in an archive, unless the archive knows the lines and the
  /// file does not.
  Future<SymbolFile?> symbolsOf(ShippedImage image) async {
    final key = image.binary.key;
    if (key == null) return null;
    for (final archive in _archives) {
      if (_symbols[key]?.detail == SymbolDetail.lines) break;
      for (final (key, found) in await symbolsIn(
        archive,
        image.name,
        _scratch,
      )) {
        _keep(key, found);
      }
    }
    return _symbols[key];
  }
}

/// The symbol files of images called [name] in [archive]: `libapp.so`, the
/// `libapp.so.sym` and `libapp.so.dbg` Gradle makes of it, or the file in a
/// dSYM.
Future<List<(ImageKey, SymbolFile)>> symbolsIn(
  ZipArchive archive,
  String name,
  Scratch scratch,
) async => [
  for (final entry in archive.files)
    if ({name, '$name.sym', '$name.dbg'}.contains(entry.name))
      if (BinaryImage.startsBinary(await entry.head(BinaryImage.headBytes)))
        if (await entry.onDisk(scratch) case final file)
          for (final image in BinaryImage.read(file))
            if (image.key case final key?
                when image.symbols != SymbolDetail.none)
              (
                key,
                (
                  file: file,
                  detail: image.symbols,
                  shown: '${archive.shown} (${entry.name})',
                ),
              ),
];
