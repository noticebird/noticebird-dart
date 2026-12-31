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
typedef SymbolFile = ({File file, SymbolDetail detail});

/// The best symbols of an image there are, and what could not be read on the
/// way: the reason when there are none.
typedef SymbolSearch = ({SymbolFile? best, CliFailure? failure});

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
    if (BinaryImage.startsBinary(head)) {
      for (final (key, found) in _symbolsInFile(stored.file)) {
        _keep(key, found);
      }
    } else if (_isMapping(head)) {
      await _keepMapping(stored);
    } else if (_archive.hasMatch(stored.name) && _isZip(head)) {
      try {
        final archive = await ZipArchive.open(
          stored.file,
          shown: shownPath(stored.file.path, _directory),
        );
        _archives.add(archive);
        for (final entry in archive.files) {
          if (_archivedMapping.hasMatch(entry.path)) {
            await _addArchivedMapping(entry);
          }
        }
      } on CliFailure {
        // Some other tool's archive, or a damaged one: what it would have held
        // is missed by the build it belongs to.
      }
    }
  }

  Future<void> _addArchivedMapping(StoredFile entry) async {
    try {
      if (_isMapping(await entry.head(_headBytes))) await _keepMapping(entry);
    } on CliFailure {
      // Damaged: the build it belongs to misses it, and no other does.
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

  Future<void> _keepMapping(StoredFile mapping) async {
    final head = latin1.decode(await mapping.head(_mappingHeadBytes));
    final id = _mappingId.firstMatch(head)?[1];
    if (id == null || _mappings.containsKey(id)) return;
    _mappings[id] = (
      file: await mapping.onDisk(_scratch),
      detail: SymbolDetail.names,
    );
  }

  /// The R8 mapping with this id, or null.
  SymbolFile? mapping(String id) => _mappings[id];

  /// The symbols of [image]: a file on its own before one in an archive,
  /// unless the archive knows the lines and the file does not.
  Future<SymbolSearch> symbolsOf(ShippedImage image) async {
    final key = image.binary?.key;
    if (key == null) return (best: null, failure: null);
    CliFailure? failure;
    for (final archive in _archives) {
      if (_symbols[key]?.detail == SymbolDetail.lines) break;
      final (:found, failure: missed) = await symbolsIn(
        archive,
        image.name,
        _scratch,
      );
      for (final (key, symbols) in found) {
        _keep(key, symbols);
      }
      failure ??= missed;
    }
    return (best: _symbols[key], failure: failure);
  }
}

/// The symbol files of images called [name] in [archive]: `libapp.so`, the
/// `libapp.so.sym` and `libapp.so.dbg` Gradle makes of it, or the file in a
/// dSYM. Of those that are damaged, which may be of another build or
/// architecture, the first is the failure.
Future<({List<(ImageKey, SymbolFile)> found, CliFailure? failure})> symbolsIn(
  ZipArchive archive,
  String name,
  Scratch scratch,
) async {
  final found = <(ImageKey, SymbolFile)>[];
  CliFailure? failure;
  for (final entry in archive.files) {
    if (!{name, '$name.sym', '$name.dbg'}.contains(entry.name)) continue;
    try {
      if (BinaryImage.startsBinary(await entry.head(BinaryImage.headBytes))) {
        found.addAll(_symbolsInFile(await entry.onDisk(scratch)));
      }
    } on CliFailure catch (damaged) {
      failure ??= damaged;
    }
  }
  return (found: found, failure: failure);
}

/// The symbols [file] holds. What cannot be read in it is left out: the image
/// it belongs to is then missed, which names it.
Iterable<(ImageKey, SymbolFile)> _symbolsInFile(File file) sync* {
  for (final image in BinaryImage.read(file).nonNulls) {
    if (image.key case final key? when image.symbols != SymbolDetail.none) {
      yield (key, (file: file, detail: image.symbols));
    }
  }
}
