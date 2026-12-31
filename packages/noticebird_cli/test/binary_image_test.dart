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

  List<BinaryImage> read(Uint8List bytes) =>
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
        final image = read(fixture(name)).single;
        expect(image.key, elf(elfArm64Id, NativeArch.arm64));
        expect(image.symbols, symbols);
      });
    }

    test('of 32 bits is read as one', () {
      final image = read(fixture('add-armv7.so')).single;
      expect(image.key, elf(elfArmv7Id, NativeArch.armv7));
      expect(image.symbols, SymbolDetail.lines);
      expect(
        read(fixture('add-armv7.so.stripped')).single.key,
        elf(elfArmv7Id, NativeArch.armv7),
      );
    });

    test('linked without a build id has no key', () {
      final image = read(fixture('add-without-id.so')).single;
      expect(image.debugId, isNull);
      expect(image.key, isNull);
    });
  });

  test('a universal Mach-O library has an image for each architecture', () {
    final images = read(fixture('Add'));
    expect(
      images.map((image) => image.key),
      unorderedEquals([
        machO(machOArm64Id, NativeArch.arm64),
        machO(machOX64Id, NativeArch.x86_64),
      ]),
    );
    expect(images.map((image) => image.symbols), [
      SymbolDetail.none,
      SymbolDetail.none,
    ]);
  });

  test('its dSYM has the same images, with lines', () {
    final images = read(fixture('Add.dwarf'));
    expect(
      images.map((image) => image.key),
      unorderedEquals([
        machO(machOArm64Id, NativeArch.arm64),
        machO(machOX64Id, NativeArch.x86_64),
      ]),
    );
    expect(images.map((image) => image.symbols), [
      SymbolDetail.lines,
      SymbolDetail.lines,
    ]);
  });

  test('a thin Mach-O file is one image', () {
    expect(
      read(arm64Of(fixture('Add.dwarf'))).single.key,
      machO(machOArm64Id, NativeArch.arm64),
    );
  });

  test('a damaged file has none, wherever it is cut or changed', () {
    for (final name in ['add-arm64.so', 'add-armv7.so', 'Add.dwarf']) {
      final whole = fixture(name);
      for (var length = 0; length < whole.length; length += 97) {
        read(whole.sublist(0, length));
      }
      for (var at = 0; at < 600; at++) {
        read(Uint8List.fromList(whole)..[at] = 0xff);
      }
    }
    expect(read(Uint8List.fromList('#!/bin/sh\n'.codeUnits)), isEmpty);
    // A Java class starts as a universal binary does.
    expect(
      BinaryImage.startsBinary(
        Uint8List.fromList([0xca, 0xfe, 0xba, 0xbe, 0, 0, 0, 0x37]),
      ),
      isFalse,
    );
  });
}
