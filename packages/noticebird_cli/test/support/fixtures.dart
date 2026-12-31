import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

/// The debug ids of the binaries `fixtures/make.sh` made.
const elfArm64Id = '4659d31c0666c08008c53871e9726088e5055219';
const elfArmv7Id = 'bc626a444603039aaec152200d927e33b72b443d';
const machOArm64Id = '4c4c448355553144a16b96196345c494';
const machOX64Id = '4c4c443355553144a13669e2cdd0868d';
const mappingId =
    '5e70ba19391781514f58d0161d028ee6754e88ce4d56fc77ef8f4b3083f4bdb8';

final Uri _folder = Isolate.resolvePackageUriSync(
  Uri.parse('package:noticebird_cli/src/cli.dart'),
)!.resolve('../../test/fixtures/');

Uint8List fixture(String name) => Uint8List.fromList(
  gzip.decode(File.fromUri(_folder.resolve('$name.gz')).readAsBytesSync()),
);

/// [binary] as if it had been linked into another one: every [id] in it is
/// [other].
Uint8List withDebugId(Uint8List binary, String id, String other) {
  List<int> bytesOf(String hex) => [
    for (var at = 0; at < hex.length; at += 2)
      int.parse(hex.substring(at, at + 2), radix: 16),
  ];
  // Latin-1 gives every byte a character of its own.
  return latin1.encode(
    latin1
        .decode(binary)
        .replaceAll(latin1.decode(bytesOf(id)), latin1.decode(bytesOf(other))),
  );
}

/// A zip archive of [files], deflated, or [stored] as Gradle keeps native
/// libraries in an APK.
Uint8List zipOf(Map<String, List<int>> files, {bool stored = false}) {
  final archive = BytesBuilder();
  final directory = BytesBuilder();
  void half(BytesBuilder to, int value) =>
      to.add([value & 0xff, value >> 8 & 0xff]);
  void word(BytesBuilder to, int value) {
    half(to, value & 0xffff);
    half(to, value >> 16);
  }

  files.forEach((name, bytes) {
    final nameBytes = utf8.encode(name);
    final data = stored ? bytes : ZLibEncoder(raw: true).convert(bytes);
    final offset = archive.length;
    // The readers under test take the sizes from the directory, as for an
    // archive that was written in one go.
    word(archive, 0x04034b50);
    for (final value in [20, 8, stored ? 0 : 8, 0, 0x21]) {
      half(archive, value);
    }
    for (var i = 0; i < 3; i++) {
      word(archive, 0);
    }
    half(archive, nameBytes.length);
    half(archive, 4);
    archive
      ..add(nameBytes)
      ..add([1, 0, 0, 0])
      ..add(data);

    word(directory, 0x02014b50);
    for (final value in [0x314, 20, 8, stored ? 0 : 8, 0, 0x21]) {
      half(directory, value);
    }
    directory.add(_crc32Of(bytes));
    word(directory, data.length);
    word(directory, bytes.length);
    half(directory, nameBytes.length);
    for (var i = 0; i < 4; i++) {
      half(directory, 0);
    }
    word(directory, 0x81a40000);
    word(directory, offset);
    directory.add(nameBytes);
  });
  final directoryOffset = archive.length;
  final directoryBytes = directory.length;
  archive.add(directory.takeBytes());
  word(archive, 0x06054b50);
  for (final value in [0, 0, files.length, files.length]) {
    half(archive, value);
  }
  word(archive, directoryBytes);
  word(archive, directoryOffset);
  half(archive, 0);
  return archive.takeBytes();
}

/// The CRC-32 of [bytes] as zip writes it: gzip ends with the same one, and
/// the length after it.
List<int> _crc32Of(List<int> bytes) {
  final packed = gzip.encode(bytes);
  return packed.sublist(packed.length - 8, packed.length - 4);
}

/// An APK's manifest in Android's binary XML, as the format is documented
/// in the platform's `ResourceTypes.h`.
Uint8List apkManifest({
  required String versionName,
  required int versionCode,
  int? versionCodeMajor,
  bool utf8Strings = false,
}) {
  final strings = [
    'versionCode',
    'versionName',
    'versionCodeMajor',
    'manifest',
    'package',
    versionName,
  ];
  final data = BytesBuilder();
  final offsets = <int>[];
  void half(BytesBuilder to, int value) =>
      to.add([value & 0xff, value >> 8 & 0xff]);
  void word(BytesBuilder to, int value) {
    half(to, value & 0xffff);
    half(to, value >> 16 & 0xffff);
  }

  for (final text in strings) {
    offsets.add(data.length);
    if (utf8Strings) {
      data
        ..add([text.length, utf8.encode(text).length])
        ..add(utf8.encode(text))
        ..addByte(0);
    } else {
      half(data, text.length);
      for (final unit in text.codeUnits) {
        half(data, unit);
      }
      half(data, 0);
    }
  }
  while (data.length % 4 != 0) {
    data.addByte(0);
  }

  Uint8List chunk(int type, int headerBytes, void Function(BytesBuilder) fill) {
    final body = BytesBuilder();
    fill(body);
    final chunk = BytesBuilder();
    half(chunk, type);
    half(chunk, headerBytes);
    word(chunk, 8 + body.length);
    chunk.add(body.takeBytes());
    return chunk.takeBytes();
  }

  final attributes = [
    // name, raw value, type, data
    (0, 0xffffffff, 0x10, versionCode),
    (1, 5, 0x3, 5),
    if (versionCodeMajor != null) (2, 0xffffffff, 0x10, versionCodeMajor),
    // One of no resource id, as `package` is.
    (4, 5, 0x3, 5),
  ];
  return chunk(0x3, 8, (xml) {
    xml
      ..add(
        chunk(0x1, 28, (pool) {
          word(pool, strings.length);
          word(pool, 0);
          word(pool, utf8Strings ? 0x100 : 0);
          word(pool, 28 + 4 * strings.length);
          word(pool, 0);
          for (final offset in offsets) {
            word(pool, offset);
          }
          pool.add(data.takeBytes());
        }),
      )
      ..add(
        chunk(0x180, 8, (ids) {
          word(ids, 0x0101021b);
          word(ids, 0x0101021c);
          word(ids, 0x01010576);
        }),
      )
      ..add(
        chunk(0x102, 16, (element) {
          word(element, 1);
          word(element, 0xffffffff);
          word(element, 0xffffffff);
          word(element, 3);
          for (final value in [20, 20, attributes.length, 0, 0, 0]) {
            half(element, value);
          }
          for (final (name, raw, type, data) in attributes) {
            word(element, 0xffffffff);
            word(element, name);
            word(element, raw);
            half(element, 8);
            element.add([0, type]);
            word(element, data);
          }
        }),
      );
  });
}

/// An app bundle's manifest: aapt2's `XmlNode`, as its `Resources.proto`
/// describes it.
Uint8List bundleManifest({
  required String versionName,
  required String versionCode,
}) {
  List<int> varint(int value) => [
    for (; value > 0x7f; value >>= 7) value & 0x7f | 0x80,
    value,
  ];
  List<int> bytes(int field, List<int> value) => [
    ...varint(field << 3 | 2),
    ...varint(value.length),
    ...value,
  ];
  List<int> attribute(String name, String value, int resourceId) => bytes(4, [
    ...bytes(1, utf8.encode('http://schemas.android.com/apk/res/android')),
    ...bytes(2, utf8.encode(name)),
    ...bytes(3, utf8.encode(value)),
    // The line it was on, a message of its own.
    ...bytes(4, [1 << 3, 2]),
    if (resourceId != 0) ...[5 << 3, ...varint(resourceId)],
  ]);
  return Uint8List.fromList(
    bytes(1, [
      ...bytes(3, utf8.encode('manifest')),
      ...attribute('versionCode', versionCode, 0x0101021b),
      ...attribute('versionName', versionName, 0x0101021c),
      ...attribute('package', 'com.example.app', 0),
      // A child element with a code of its own.
      ...bytes(5, bytes(1, attribute('versionCode', '99', 0x0101021b))),
    ]),
  );
}

/// The arm64 half of the universal binary [binary].
Uint8List arm64Of(Uint8List binary) {
  final view = ByteData.sublistView(binary);
  for (var at = 8; ; at += 20) {
    if (view.getUint32(at) != 0x0100000c) continue;
    final offset = view.getUint32(at + 8);
    return binary.sublist(offset, offset + view.getUint32(at + 12));
  }
}
