import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'failure.dart';
import 'stored_file.dart';

/// A file in a [ZipArchive].
typedef ZipEntry = ({
  String name,
  int method,
  int crc32,
  int headerOffset,
  int compressedBytes,
  int bytes,
});

/// Reads the zip archives a build consists of (`.ipa`, `.aab`, `.apk`) and
/// its symbols come in, a piece at a time.
final class ZipArchive {
  ZipArchive._(this._file, this.shown, this._entries);

  final File _file;

  /// How the archive is named in the output.
  final String shown;
  final List<ZipEntry> _entries;

  /// The most an entry may expand to: what a debug file may.
  static const maxExpandedBytes = 2 * 1024 * 1024 * 1024;

  static const _endRecordBytes = 22;
  static const _maxCommentBytes = 0xffff;

  /// Opens [file]; [shown] names it in a [CliFailure] when it is no archive
  /// this reads.
  static Future<ZipArchive> open(File file, {required String shown}) async {
    final open = await file.open();
    try {
      return ZipArchive._(file, shown, _directory(open));
    } on FormatException catch (error) {
      throw CliFailure('$shown is no zip archive: ${error.message}.');
    } finally {
      await open.close();
    }
  }

  /// Its files, in the order of their paths; its folders are left out.
  late final List<StoredFile> files = [
    for (final entry in _entries) FileInArchive(this, entry),
  ]..sort((a, b) => a.path.compareTo(b.path));

  static List<ZipEntry> _directory(RandomAccessFile file) {
    ByteData view(int offset, int count) {
      if (offset < 0 || offset + count > file.lengthSync()) {
        throw const FormatException('it ends too early');
      }
      file.setPositionSync(offset);
      return ByteData.sublistView(file.readSync(count));
    }

    final length = file.lengthSync();
    final tailBytes = min(length, _endRecordBytes + _maxCommentBytes);
    final tail = view(length - tailBytes, tailBytes);
    var end = tailBytes - _endRecordBytes;
    while (end >= 0 && tail.getUint32(end, Endian.little) != 0x06054b50) {
      end--;
    }
    if (end < 0) throw const FormatException('it has no directory');
    final count = tail.getUint16(end + 10, Endian.little);
    final offset = tail.getUint32(end + 16, Endian.little);
    if (count == 0xffff || offset == 0xffffffff) {
      throw const FormatException(
        'it is a zip64 one, over 4 GiB or 65535 files',
      );
    }
    final directory = view(offset, tail.getUint32(end + 12, Endian.little));
    final entries = <ZipEntry>[];
    var at = 0;
    for (var index = 0; index < count; index++) {
      if (at + 46 > directory.lengthInBytes ||
          directory.getUint32(at, Endian.little) != 0x02014b50) {
        throw const FormatException('its directory is damaged');
      }
      final nameEnd = at + 46 + directory.getUint16(at + 28, Endian.little);
      final next =
          nameEnd +
          directory.getUint16(at + 30, Endian.little) +
          directory.getUint16(at + 32, Endian.little);
      if (next > directory.lengthInBytes) {
        throw const FormatException('its directory is damaged');
      }
      final name = utf8.decode(
        Uint8List.sublistView(directory, at + 46, nameEnd),
        allowMalformed: true,
      );
      if (!name.endsWith('/')) {
        entries.add((
          name: name,
          method: directory.getUint16(at + 10, Endian.little),
          crc32: directory.getUint32(at + 16, Endian.little),
          headerOffset: directory.getUint32(at + 42, Endian.little),
          compressedBytes: directory.getUint32(at + 20, Endian.little),
          bytes: directory.getUint32(at + 24, Endian.little),
        ));
      }
      at = next;
    }
    return entries;
  }

  /// [entry] expanded. It fails when that is not what the directory says, by
  /// its length and its CRC-32, or is more than a debug file may be.
  Stream<List<int>> read(ZipEntry entry) async* {
    if (entry.method != _stored && entry.method != _deflate) {
      throw _damaged(entry);
    }
    final open = await _file.open();
    final Uint8List header;
    try {
      await open.setPosition(entry.headerOffset);
      header = await open.read(30);
    } finally {
      await open.close();
    }
    if (header.length < 30) throw _damaged(entry);
    final view = ByteData.sublistView(header);
    final start =
        entry.headerOffset +
        30 +
        view.getUint16(26, Endian.little) +
        view.getUint16(28, Endian.little);
    final compressed = _file.openRead(start, start + entry.compressedBytes);
    final crc = _Crc32();
    var bytes = 0;
    try {
      await for (final chunk
          in entry.method == _deflate
              ? compressed.transform(ZLibDecoder(raw: true))
              : compressed) {
        bytes += chunk.length;
        if (bytes > entry.bytes || bytes > maxExpandedBytes) {
          throw _damaged(entry);
        }
        crc.add(chunk);
        yield chunk;
      }
    } on FormatException {
      throw _damaged(entry);
    }
    if (bytes != entry.bytes || crc.value != entry.crc32) {
      throw _damaged(entry);
    }
  }

  CliFailure _damaged(ZipEntry entry) => CliFailure(
    'the file ${entry.name.split('/').last} cannot be taken out of $shown.',
  );
}

/// An archive as it is declared: what it hashes to and how long it is.
typedef PackedFile = ({File file, String sha256, int bytes});

/// Packs [source] as the one file, called [name], of the zip archive
/// [target]. The same file gives the same archive every time, so a run that
/// was cut short is taken up again where it was.
Future<PackedFile> packFile(
  File source,
  File target, {
  required String name,
}) async {
  final nameBytes = utf8.encode(name);
  final crc = _Crc32();
  var bytes = 0;
  final out = await target.open(mode: FileMode.write);
  try {
    await out.writeFrom(_localHeader(nameBytes, crc: 0, packed: 0, bytes: 0));
    final dataOffset = 30 + nameBytes.length;
    await for (final chunk
        in source
            .openRead()
            .map((chunk) {
              crc.add(chunk);
              bytes += chunk.length;
              return chunk;
            })
            .transform(ZLibEncoder(raw: true))) {
      await out.writeFrom(chunk);
    }
    final directoryOffset = await out.position();
    final packed = directoryOffset - dataOffset;
    await out.writeFrom(
      _directoryAndEnd(
        nameBytes,
        crc: crc.value,
        packed: packed,
        bytes: bytes,
        directoryOffset: directoryOffset,
      ),
    );
    await out.setPosition(0);
    await out.writeFrom(
      _localHeader(nameBytes, crc: crc.value, packed: packed, bytes: bytes),
    );
  } finally {
    await out.close();
  }
  return (
    file: target,
    sha256: '${await sha256.bind(target.openRead()).first}',
    bytes: await target.length(),
  );
}

/// 1980-01-01, the first day a zip archive can name.
const _date = 0x21;
const _stored = 0;
const _deflate = 8;
const _version = 20;

Uint8List _localHeader(
  List<int> name, {
  required int crc,
  required int packed,
  required int bytes,
}) =>
    (_Record()
          ..word(0x04034b50)
          ..half(_version)
          ..half(0)
          ..half(_deflate)
          ..half(0)
          ..half(_date)
          ..word(crc)
          ..word(packed)
          ..word(bytes)
          ..half(name.length)
          ..half(0)
          ..text(name))
        .take();

Uint8List _directoryAndEnd(
  List<int> name, {
  required int crc,
  required int packed,
  required int bytes,
  required int directoryOffset,
}) =>
    (_Record()
          ..word(0x02014b50)
          ..half(_version)
          ..half(_version)
          ..half(0)
          ..half(_deflate)
          ..half(0)
          ..half(_date)
          ..word(crc)
          ..word(packed)
          ..word(bytes)
          ..half(name.length)
          // No extra field, comment, second disk or attributes.
          ..half(0)
          ..half(0)
          ..half(0)
          ..half(0)
          ..word(0)
          ..word(0)
          ..text(name)
          ..word(0x06054b50)
          ..half(0)
          ..half(0)
          ..half(1)
          ..half(1)
          ..word(46 + name.length)
          ..word(directoryOffset)
          ..half(0))
        .take();

final class _Record {
  final _bytes = BytesBuilder();

  void half(int value) => _bytes
    ..addByte(value & 0xff)
    ..addByte(value >> 8 & 0xff);

  void word(int value) {
    half(value & 0xffff);
    half(value >> 16);
  }

  void text(List<int> bytes) => _bytes.add(bytes);

  Uint8List take() => _bytes.takeBytes();
}

final class _Crc32 {
  static final _table = Uint32List.fromList([
    for (var byte = 0; byte < 256; byte++)
      Iterable<int>.generate(8).fold(
        byte,
        (value, _) => value.isOdd ? value >> 1 ^ 0xedb88320 : value >> 1,
      ),
  ]);

  int _value = 0xffffffff;

  int get value => _value ^ 0xffffffff;

  void add(List<int> bytes) {
    var value = _value;
    for (final byte in bytes) {
      value = _table[(value ^ byte) & 0xff] ^ value >> 8;
    }
    _value = value;
  }
}
