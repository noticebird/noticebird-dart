import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:noticebird/noticebird.dart';

/// The two formats a phone's native code comes in.
enum BinaryFormat { machO, elf }

/// What a file can tell of the functions in it, least first.
enum SymbolDetail {
  /// Nothing: a stripped binary, or a Mach-O binary, whose symbols are in
  /// its dSYM.
  none,

  /// The names of the functions.
  names,

  /// The names and the source lines.
  lines,
}

/// Names one binary of a build and the file with its symbols alike.
typedef ImageKey = ({BinaryFormat format, String debugId, NativeArch arch});

/// One architecture of a native binary or of a file with its symbols, read
/// from the file's own bytes: never from its name, which says nothing about
/// the build it is of.
final class BinaryImage {
  const BinaryImage({
    required this.format,
    required this.debugId,
    required this.arch,
    required this.symbols,
  });

  final BinaryFormat format;

  /// Mach-O's `LC_UUID` or ELF's GNU build id, in lowercase hex; null when
  /// the binary was linked without one.
  final String? debugId;

  /// Null for an architecture a crash report has no name for.
  final NativeArch? arch;
  final SymbolDetail symbols;

  /// Null for an image no crash report can name: without a debug id of the
  /// length the protocol takes, or without a known architecture.
  ImageKey? get key => switch ((debugId, arch)) {
    (final debugId?, final arch?)
        when NativeImage.debugIdPattern.hasMatch(debugId) =>
      (format: format, debugId: debugId, arch: arch),
    _ => null,
  };

  /// How many bytes [startsBinary] needs.
  static const headBytes = 8;

  /// Whether a file that starts with [head] is a binary of either format.
  static bool startsBinary(Uint8List head) {
    if (head.length < headBytes) return false;
    final view = ByteData.sublistView(head);
    return view.getUint32(0) == _elfMagic ||
        _isUniversal(view) ||
        _machOWidth(view) != null;
  }

  /// The images in [file], one for each architecture: none when the file is no
  /// binary, and null for one that cannot be read, because it is damaged, of a
  /// kind this does not know, or in a file that does not open.
  static List<BinaryImage?> read(File file) {
    final RandomAccessFile open;
    try {
      open = file.openSync();
    } on FileSystemException {
      return const [null];
    }
    try {
      return _orUnreadable(() {
        final head = open.readSync(headBytes);
        if (!startsBinary(head)) return const [];
        final reader = _Reader(open);
        final view = ByteData.sublistView(head);
        if (view.getUint32(0) == _elfMagic) return [_elf(reader)];
        return _isUniversal(view)
            ? _universal(reader, view)
            : _machO(reader, 0);
      });
    } finally {
      open.closeSync();
    }
  }

  /// What [read] answers, or one image that cannot be read.
  static List<BinaryImage?> _orUnreadable(List<BinaryImage?> Function() read) {
    try {
      return read();
    } on _Malformed {
      return const [null];
    } on FileSystemException {
      return const [null];
    }
  }

  /// The debug sections a symbolizer needs, each with bytes, to tell the
  /// lines; an ELF file puts a `.` before the name, a Mach-O file `__`. The old
  /// compressed form (`.zdebug_line`) gives none.
  static const _lineSections = ['debug_info', 'debug_abbrev', 'debug_line'];

  /// Whether [sections], those with bytes, tell the lines.
  static bool _haveLines(Set<String> sections, String prefix) =>
      _lineSections.every((name) => sections.contains('$prefix$name'));

  // Mach-O -------------------------------------------------------------------

  static const _maxSlices = 16;
  static const _maxLoadCommandBytes = 1024 * 1024;

  /// A universal binary, whose header is big-endian. Java's class files
  /// start the same and count far more than [_maxSlices] there.
  static bool _isUniversal(ByteData head) =>
      const {0xcafebabe, 0xcafebabf}.contains(head.getUint32(0)) &&
      head.getUint32(4) <= _maxSlices;

  /// Each half of a universal binary on its own: a bad one does not cost the
  /// others.
  static List<BinaryImage?> _universal(_Reader reader, ByteData head) {
    final wide = head.getUint32(0) == 0xcafebabf;
    final entryBytes = wide ? 32 : 20;
    final slices = reader.view(8, head.getUint32(4) * entryBytes);
    if (slices.lengthInBytes == 0) throw const _Malformed();
    return [
      for (var at = 0; at < slices.lengthInBytes; at += entryBytes)
        ..._orUnreadable(
          () => _machO(
            reader,
            wide ? slices.getUint64(at + 8) : slices.getUint32(at + 8),
          ),
        ),
    ];
  }

  /// Whether the Mach-O file that starts with [head] is a 64-bit one; null
  /// when it is no Mach-O file.
  static bool? _machOWidth(ByteData head) =>
      switch (head.getUint32(0, Endian.little)) {
        0xfeedface => false,
        0xfeedfacf => true,
        _ => null,
      };

  /// An object file on its way to the linker, and an archive of them (a
  /// static library): no binary of its own.
  static const _objectFile = 0x1;
  static const _objectArchiveMagic = 0x213c6172;
  static const _dsymFile = 0xa;

  /// The image at [offset], or none for what the linker takes.
  static List<BinaryImage> _machO(_Reader reader, int offset) {
    final magic = reader.view(offset, 4);
    if (magic.getUint32(0) == _objectArchiveMagic) return const [];
    final wide = _machOWidth(magic);
    if (wide == null) throw const _Malformed();
    final header = reader.view(offset, 28);
    int word(int at) => header.getUint32(at, Endian.little);
    final type = word(12);
    if (type == _objectFile) return const [];
    final commandBytes = word(20);
    if (commandBytes > _maxLoadCommandBytes) throw const _Malformed();
    final commands = reader.view(offset + (wide ? 32 : 28), commandBytes);
    String? debugId;
    final sections = <String>{};
    var at = 0;
    while (at + 8 <= commandBytes) {
      final command = commands.getUint32(at, Endian.little);
      final size = commands.getUint32(at + 4, Endian.little);
      if (size < 8 || at + size > commandBytes) throw const _Malformed();
      switch (command) {
        case 0x1b when size >= 24:
          debugId ??= _hex(commands, at + 8, 16);
        case 0x19 when wide:
          for (var each = at + 72; each + 80 <= at + size; each += 80) {
            if (commands.getUint64(each + 40, Endian.little) == 0) continue;
            sections.add(_text(commands, each, 16));
          }
        case 0x1 when !wide:
          for (var each = at + 56; each + 68 <= at + size; each += 68) {
            if (commands.getUint32(each + 36, Endian.little) == 0) continue;
            sections.add(_text(commands, each, 16));
          }
      }
      at += size;
    }
    return [
      BinaryImage(
        format: BinaryFormat.machO,
        debugId: debugId,
        arch: _machOArch(word(4), word(8) & 0xffffff),
        symbols: type != _dsymFile
            ? SymbolDetail.none
            : _haveLines(sections, '__')
            ? SymbolDetail.lines
            : SymbolDetail.names,
      ),
    ];
  }

  static NativeArch? _machOArch(int cpu, int subtype) => switch (cpu) {
    0x0100000c => subtype == 2 ? NativeArch.arm64e : NativeArch.arm64,
    12 => NativeArch.armv7,
    0x01000007 => NativeArch.x86_64,
    7 => NativeArch.x86,
    _ => null,
  };

  // ELF ----------------------------------------------------------------------

  static const _elfMagic = 0x7f454c46;
  static const _maxTableBytes = 16 * 1024 * 1024;
  static const _maxNoteBytes = 64 * 1024;

  static const _symbolTable = 2;
  static const _noteSection = 7;
  static const _withoutBytes = 8;
  static const _noteSegment = 4;

  static BinaryImage _elf(_Reader reader) {
    final ident = reader.view(0, 16);
    final wide = switch (ident.getUint8(4)) {
      1 => false,
      2 => true,
      _ => throw const _Malformed(),
    };
    if (ident.getUint8(5) != 1) throw const _Malformed();
    final header = reader.view(0, wide ? 64 : 52);
    int half(int at) => header.getUint16(at, Endian.little);
    int word(ByteData view, int at) => wide
        ? view.getUint64(at, Endian.little)
        : view.getUint32(at, Endian.little);
    ByteData table(int offset, int entryBytes, int count, int leastBytes) {
      if (count == 0) return ByteData(0);
      if (entryBytes < leastBytes || entryBytes * count > _maxTableBytes) {
        throw const _Malformed();
      }
      return reader.view(offset, entryBytes * count);
    }

    ({String? debugId, SymbolDetail symbols}) fromSections() {
      final sectionBytes = half(wide ? 58 : 46);
      final sections = table(
        word(header, wide ? 40 : 32),
        sectionBytes,
        half(wide ? 60 : 48),
        wide ? 64 : 40,
      );
      ({int type, int offset, int bytes, int name}) section(int at) => (
        type: sections.getUint32(at + 4, Endian.little),
        offset: word(sections, at + (wide ? 24 : 16)),
        bytes: word(sections, at + (wide ? 32 : 20)),
        name: sections.getUint32(at, Endian.little),
      );
      final namesAt = half(wide ? 62 : 50) * sectionBytes;
      final names = namesAt < sections.lengthInBytes ? section(namesAt) : null;
      String? debugId;
      var hasSymbols = false;
      final withBytes = <String>{};
      for (var at = 0; at < sections.lengthInBytes; at += sectionBytes) {
        final (:type, :offset, :bytes, :name) = section(at);
        if (bytes == 0 || type == _withoutBytes) continue;
        if (type == _noteSection) debugId ??= _buildId(reader, offset, bytes);
        if (type == _symbolTable) hasSymbols = true;
        if (names != null && name < names.bytes) {
          // Long enough to tell `.debug_abbrev` from `.debug_abbrev.dwo`.
          final count = min(14, names.bytes - name);
          withBytes.add(
            _text(reader.view(names.offset + name, count), 0, count),
          );
        }
      }
      return (
        debugId: debugId,
        // The names come from the symbol table: without one a file is not
        // taken, whatever else it holds.
        symbols: !hasSymbols
            ? SymbolDetail.none
            : _haveLines(withBytes, '.')
            ? SymbolDetail.lines
            : SymbolDetail.names,
      );
    }

    String? idFromSegments() {
      final segmentBytes = half(wide ? 54 : 42);
      final segments = table(
        word(header, wide ? 32 : 28),
        segmentBytes,
        half(wide ? 56 : 44),
        wide ? 56 : 32,
      );
      for (var at = 0; at < segments.lengthInBytes; at += segmentBytes) {
        if (segments.getUint32(at, Endian.little) != _noteSegment) continue;
        final id = _buildId(
          reader,
          word(segments, at + (wide ? 8 : 4)),
          word(segments, at + (wide ? 32 : 16)),
        );
        if (id != null) return id;
      }
      return null;
    }

    // A packed library may have lost its sections, or hold bad ones; what the
    // system loads, and reads the id from, are its segments.
    ({String? debugId, SymbolDetail symbols})? sections;
    try {
      sections = fromSections();
    } on _Malformed {
      sections = null;
    }
    final debugId = sections?.debugId ?? idFromSegments();
    // Only sections that read can say that there is no id.
    if (sections == null && debugId == null) throw const _Malformed();
    return BinaryImage(
      format: BinaryFormat.elf,
      debugId: debugId,
      arch: switch (half(18)) {
        183 => NativeArch.arm64,
        40 => NativeArch.armv7,
        62 => NativeArch.x86_64,
        3 => NativeArch.x86,
        _ => null,
      },
      symbols: sections?.symbols ?? SymbolDetail.none,
    );
  }

  /// The GNU build id among the notes at [offset], or null.
  static String? _buildId(_Reader reader, int offset, int bytes) {
    final notes = reader.view(offset, min(bytes, _maxNoteBytes));
    int padded(int size) => (size + 3) & ~3;
    var at = 0;
    while (at + 12 <= notes.lengthInBytes) {
      final nameBytes = notes.getUint32(at, Endian.little);
      final idBytes = notes.getUint32(at + 4, Endian.little);
      final type = notes.getUint32(at + 8, Endian.little);
      final id = at + 12 + padded(nameBytes);
      if (id + idBytes > notes.lengthInBytes) return null;
      if (type == 3 && nameBytes == 4 && _text(notes, at + 12, 4) == 'GNU') {
        return _hex(notes, id, idBytes);
      }
      at = id + padded(idBytes);
    }
    return null;
  }

  static String _hex(ByteData view, int offset, int count) => [
    for (var at = offset; at < offset + count; at++)
      view.getUint8(at).toRadixString(16).padLeft(2, '0'),
  ].join();

  /// The zero-terminated text of at most [count] bytes at [offset].
  static String _text(ByteData view, int offset, int count) =>
      String.fromCharCodes(
        Uint8List.sublistView(
          view,
          offset,
          offset + count,
        ).takeWhile((byte) => byte != 0),
      );
}

final class _Malformed implements Exception {
  const _Malformed();
}

/// Reads within the bounds of a file.
final class _Reader {
  _Reader(this._file) : _length = _file.lengthSync();

  final RandomAccessFile _file;
  final int _length;

  ByteData view(int offset, int count) {
    // A 64-bit field may read as negative.
    if (offset < 0 || count < 0 || offset > _length - count) {
      throw const _Malformed();
    }
    _file.setPositionSync(offset);
    return ByteData.sublistView(_file.readSync(count));
  }
}
