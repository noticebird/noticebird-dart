import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:noticebird_cli/src/failure.dart';
import 'package:noticebird_cli/src/zip_archive.dart';
import 'package:test/test.dart';

import 'support/fixtures.dart';

void main() {
  late Directory folder;

  setUp(() => folder = Directory.systemTemp.createTempSync('zip-archive-'));
  tearDown(() => folder.deleteSync(recursive: true));

  /// The one file of [archive], taken out.
  Future<List<int>> taken(List<int> archive) async {
    final file = File('${folder.path}/some.zip')..writeAsBytesSync(archive);
    final entry = (await ZipArchive.open(file, shown: 'some.zip')).files.single;
    return [await for (final chunk in entry.read()) ...chunk];
  }

  final refused = throwsA(
    isA<CliFailure>().having(
      (failure) => failure.message,
      'message',
      'the file a.so cannot be taken out of some.zip.',
    ),
  );
  final content = utf8.encode('some library, or what is left of it. ' * 40);

  for (final stored in [true, false]) {
    group(stored ? 'a stored file' : 'a deflated file', () {
      late Uint8List archive;

      /// Where the entry of the directory starts.
      int directory() => ByteData.sublistView(
        archive,
      ).getUint32(archive.length - 6, Endian.little);

      setUp(() => archive = zipOf({'lib/a.so': content}, stored: stored));

      test('comes out as it went in', () async {
        expect(await taken(archive), content);
      });

      test('shorter than the directory says is refused', () async {
        ByteData.sublistView(
          archive,
        ).setUint32(directory() + 24, content.length + 1, Endian.little);
        await expectLater(taken(archive), refused);
      });

      test('longer than the directory says is refused', () async {
        ByteData.sublistView(
          archive,
        ).setUint32(directory() + 24, content.length - 1, Endian.little);
        await expectLater(taken(archive), refused);
      });

      test('with another CRC-32 than the directory says is refused', () async {
        archive[directory() + 16] ^= 1;
        await expectLater(taken(archive), refused);
      });

      test('packed in a way this does not read is refused, not left '
          'out', () async {
        archive[directory() + 10] = 14;
        await expectLater(taken(archive), refused);
      });
    });
  }

  test('a file with a changed byte is refused', () async {
    final archive = zipOf({'lib/a.so': content}, stored: true);
    archive[archive.length ~/ 2] ^= 0xff;
    await expectLater(taken(archive), refused);
  });

  test('what packFile packed comes out again', () async {
    final source = File('${folder.path}/a.so')..writeAsBytesSync(content);
    final packed = await packFile(
      source,
      File('${folder.path}/packed.zip'),
      name: 'a.so',
    );
    expect(await taken(packed.file.readAsBytesSync()), content);
  });
}
