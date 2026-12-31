import 'dart:io';
import 'dart:typed_data';

import 'zip_archive.dart';

/// A file of a build, in a folder or in an archive: an `.xcarchive` and an
/// `.ipa` hold the same app.
abstract interface class StoredFile {
  /// Its path within the folder or archive, with `/` between its parts.
  String get path;

  /// Its first [count] bytes, or all it has.
  Future<Uint8List> head(int count);

  Stream<List<int>> read();

  /// The file itself, or a copy of it in [scratch].
  Future<File> onDisk(Scratch scratch);
}

extension StoredFileName on StoredFile {
  String get name => path.split('/').last;
}

/// The command's own folder for what it takes out of archives, downloads and
/// packs. It names the files in it itself: a name from an archive is never
/// written to.
final class Scratch {
  Scratch(this.directory);

  final Directory directory;
  int _files = 0;

  File newFile() => File('${directory.path}/${_files++}');
}

/// The files below [directory], in the order of their paths. A link is not
/// followed: what it leads to may lie outside the build.
Future<List<StoredFile>> filesBelow(Directory directory) async {
  final root = directory.path.replaceFirst(RegExp(r'[/\\]+$'), '');
  final files = <StoredFile>[
    await for (final entity in directory.list(
      recursive: true,
      followLinks: false,
    ))
      if (entity is File)
        FileOnDisk(
          entity,
          entity.path.substring(root.length + 1).replaceAll(r'\', '/'),
        ),
  ];
  return files..sort((a, b) => a.path.compareTo(b.path));
}

final class FileOnDisk implements StoredFile {
  const FileOnDisk(this.file, this.path);

  final File file;

  @override
  final String path;

  @override
  Future<Uint8List> head(int count) async {
    final open = await file.open();
    try {
      return await open.read(count);
    } finally {
      await open.close();
    }
  }

  @override
  Stream<List<int>> read() => file.openRead();

  @override
  Future<File> onDisk(Scratch scratch) async => file;
}

final class FileInArchive implements StoredFile {
  const FileInArchive(this._archive, this._entry);

  final ZipArchive _archive;
  final ZipEntry _entry;

  @override
  String get path => _entry.name;

  @override
  Future<Uint8List> head(int count) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in read()) {
      bytes.add(chunk);
      if (bytes.length >= count) break;
    }
    final head = bytes.takeBytes();
    return head.length > count ? Uint8List.sublistView(head, 0, count) : head;
  }

  @override
  Stream<List<int>> read() => _archive.read(_entry);

  @override
  Future<File> onDisk(Scratch scratch) async {
    final file = scratch.newFile();
    await read().pipe(file.openWrite());
    return file;
  }
}
