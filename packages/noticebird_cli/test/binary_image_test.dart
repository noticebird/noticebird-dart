import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:noticebird/noticebird.dart';
import 'package:noticebird_cli/src/binary_image.dart';
import 'package:test/test.dart';

import 'support/fixtures.dart';

void main() {
  late Directory folder;

  setUp(() => folder = Directory.systemTemp.createTempSync('binary-image-'));
  tearDown(() => folder.deleteSync(recursive: true));

  List<BinaryImage?> read(Uint8List bytes) =>
      BinaryImage.read(File('${folder.path}/binary')..writeAsBytesSync(bytes));

  ImageKey elf(String id, NativeArch arch) =>
      (format: BinaryFormat.elf, debugId: id, arch: arch);
  ImageKey machO(String id, NativeArch arch) =>
      (format: BinaryFormat.machO, debugId: id, arch: arch);

  group('an ELF library', () {
    for (final (name, symbols) in [
      ('add-arm64.so', SymbolDetail.lines),
      ('add-arm64.so.dbg', SymbolDetail.lines),
      ('add-arm64.so.sym', SymbolDetail.names),
      ('add-arm64.so.stripped', SymbolDetail.none),
      ('add-arm64.so.packed', SymbolDetail.none),
    ]) {
      test('$name has the same id and ${symbols.name}', () {
        final image = read(fixture(name)).single!;
        expect(image.key, elf(elfArm64Id, NativeArch.arm64));
        expect(image.symbols, symbols);
      });
    }

    test('of 32 bits is read as one', () {
      final image = read(fixture('add-armv7.so')).single!;
      expect(image.key, elf(elfArmv7Id, NativeArch.armv7));
      expect(image.symbols, SymbolDetail.lines);
      expect(
        read(fixture('add-armv7.so.stripped')).single!.key,
        elf(elfArmv7Id, NativeArch.armv7),
      );
    });

    test('linked without a build id has no key', () {
      final image = read(fixture('add-without-id.so')).single!;
      expect(image.debugId, isNull);
      expect(image.key, isNull);
    });
  });

  test('a universal Mach-O library has an image for each architecture', () {
    final images = read(fixture('Add'));
    expect(
      images.map((image) => image!.key),
      unorderedEquals([
        machO(machOArm64Id, NativeArch.arm64),
        machO(machOX64Id, NativeArch.x86_64),
      ]),
    );
    expect(images.map((image) => image!.symbols), [
      SymbolDetail.none,
      SymbolDetail.none,
    ]);
  });

  test('its dSYM has the same images, with lines', () {
    final images = read(fixture('Add.dwarf'));
    expect(
      images.map((image) => image!.key),
      unorderedEquals([
        machO(machOArm64Id, NativeArch.arm64),
        machO(machOX64Id, NativeArch.x86_64),
      ]),
    );
    expect(images.map((image) => image!.symbols), [
      SymbolDetail.lines,
      SymbolDetail.lines,
    ]);
  });

  group('without one of the three sections lines are read from, it has names '
      'only', () {
    /// [binary] with the name [section], where it stands whole, made [other].
    Uint8List renamed(Uint8List binary, String section, String other) =>
        latin1.encode(
          latin1
              .decode(binary)
              .replaceAll(
                '$section\x00',
                other.padRight(section.length + 1, '\x00'),
              ),
        );

    for (final name in ['info', 'abbrev', 'line']) {
      test('$name, in an ELF file', () {
        final file = renamed(
          fixture('add-arm64.so.dbg'),
          '.debug_$name',
          '.other_$name',
        );
        expect(read(file).single!.symbols, SymbolDetail.names);
      });

      test('$name, or no bytes in it, in a dSYM', () {
        final dsym = arm64Of(fixture('Add.dwarf'));
        final file = renamed(dsym, '__debug_$name', '__other_$name');
        expect(read(file).single!.symbols, SymbolDetail.names);

        final section = latin1.decode(dsym).indexOf('__debug_$name\x00');
        dsym.fillRange(section + 40, section + 48, 0);
        expect(read(dsym).single!.symbols, SymbolDetail.names);
      });
    }

    test('the old compressed form is none of them', () {
      final file = renamed(
        renamed(fixture('add-arm64.so.dbg'), '.debug_line', '.other_line'),
        '.debug_abbrev',
        '.zdebug_line',
      );
      expect(read(file).single!.symbols, SymbolDetail.names);
    });
  });

  test('a thin Mach-O file is one image', () {
    expect(
      read(arm64Of(fixture('Add.dwarf'))).single!.key,
      machO(machOArm64Id, NativeArch.arm64),
    );
  });

  group('a damaged file', () {
    /// What reading [bytes] may answer: nothing for what no binary starts
    /// with, and otherwise for each image one of [keys], or that it cannot be
    /// read.
    void expectOwned(Uint8List bytes, Set<ImageKey> keys, String reason) {
      final images = read(bytes);
      if (!BinaryImage.startsBinary(bytes)) {
        expect(images, isEmpty, reason: reason);
        return;
      }
      expect(images, isNotEmpty, reason: reason);
      for (final image in images.nonNulls) {
        expect(keys, contains(image.key), reason: reason);
      }
    }

    for (final (name, keys) in [
      ('add-arm64.so', {elf(elfArm64Id, NativeArch.arm64)}),
      ('add-armv7.so', {elf(elfArmv7Id, NativeArch.armv7)}),
      (
        'Add.dwarf',
        {
          machO(machOArm64Id, NativeArch.arm64),
          machO(machOX64Id, NativeArch.x86_64),
        },
      ),
    ]) {
      test('$name is never taken for no binary, wherever it is cut', () {
        final whole = fixture(name);
        for (var length = 0; length < whole.length; length += 97) {
          expectOwned(whole.sublist(0, length), keys, 'cut at $length');
        }
      });

      test('$name is never taken for no binary, whatever changed', () {
        final whole = fixture(name);
        for (var at = 0; at < 600; at++) {
          final changed = Uint8List.fromList(whole)..[at] = 0xff;
          final images = read(changed);
          expect(
            images.isEmpty,
            !BinaryImage.startsBinary(changed),
            reason: 'changed at $at',
          );
        }
      });
    }

    test('an ELF library cut to nothing but its header cannot be read', () {
      expect(read(fixture('add-arm64.so').sublist(0, 64)), [null]);
    });

    test('an ELF library whose sections are gone keeps its id', () {
      final whole = fixture('add-arm64.so.stripped');
      // The section table is the last thing in the file.
      final cut = read(whole.sublist(0, whole.length - 1)).single!;
      expect(cut.key, elf(elfArm64Id, NativeArch.arm64));
      expect(cut.symbols, SymbolDetail.none);
    });

    test('with symbols whose section table is gone is no symbol file', () {
      final whole = fixture('add-arm64.so');
      expect(
        read(whole.sublist(0, whole.length - 1)).single!.symbols,
        SymbolDetail.none,
      );
    });

    test('an ELF library without a readable section table or an id among its '
        'segments cannot be read', () {
      final whole = fixture('add-without-id.so');
      expect(read(whole.sublist(0, whole.length - 1)), [null]);
    });

    test('a bad half of a universal binary leaves the good one', () {
      final universal = fixture('Add');
      final offset = ByteData.sublistView(universal).getUint32(8 + 20 + 8);
      final good = read(universal).first!.key;
      for (final (what, at) in [('magic', 0), ('command size', 32 + 7)]) {
        final images = read(
          Uint8List.fromList(universal)..[offset + at] = 0xff,
        );
        expect(images, hasLength(2), reason: what);
        expect(images.first!.key, good, reason: what);
        expect(images.last, isNull, reason: what);
      }
    });
  });

  test('what is no binary of its own has no image', () {
    expect(read(Uint8List.fromList('#!/bin/sh\n'.codeUnits)), isEmpty);
    expect(read(Uint8List(0)), isEmpty);
    // A Java class starts as a universal binary does.
    expect(
      read(Uint8List.fromList([0xca, 0xfe, 0xba, 0xbe, 0, 0, 0, 0x37])),
      isEmpty,
    );
    // An object file, and an archive of them in a universal static library.
    expect(read(arm64Of(fixture('Add'))..[12] = 1), isEmpty);
    final static = fixture('Add');
    for (final entry in [8, 28]) {
      final offset = ByteData.sublistView(static).getUint32(entry + 8);
      static.setAll(offset, '!<arch>\n'.codeUnits);
    }
    expect(read(static), isEmpty);
  });

  test('a file that does not open cannot be read', () {
    expect(BinaryImage.read(File('${folder.path}/gone')), [null]);
  });
}
