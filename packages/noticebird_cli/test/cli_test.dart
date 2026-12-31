import 'package:test/test.dart';

import 'support/app_folder.dart';

void main() {
  late AppFolder app;

  setUp(() => app = AppFolder()..buildAndroid());

  Future<void> refuses(
    List<String> arguments,
    String words, {
    String? key = 'noticebird_sk_of-a-test',
  }) async {
    app.environment.clear();
    if (key != null) app.environment['NOTICEBIRD_UPLOAD_KEY'] = key;
    final run = await app.run(arguments);
    expect(run.exitCode, 64);
    expect(run.err, contains(words));
    expect(run.err, contains('Usage: dart run noticebird_cli upload-symbols'));
    expect(run.out, isEmpty);
  }

  test('it wants the upload key, from the environment', () async {
    await refuses(['upload-symbols'], 'NOTICEBIRD_UPLOAD_KEY', key: null);
    await refuses(['upload-symbols'], 'noticebird_sk_', key: 'something');
  });

  test('it refuses the key an app sends with, and does not show it', () async {
    await refuses(
      ['upload-symbols'],
      'publishable key',
      key: 'noticebird_pk_of-a-test',
    );
    final run = await app.uploadSymbols();
    expect(run.err, isNot(contains('of-a-test')));
  });

  test('it does not show a key that was given as an argument', () async {
    const secret = 'noticebird_sk_by-mistake';
    for (final arguments in [
      ['upload-symbols', secret],
      ['upload-symbols', '--key=$secret'],
      ['upload-symbols', '--key', secret],
      [secret],
    ]) {
      final run = await app.run(arguments);
      expect(run.exitCode, 64);
      expect('${run.out}${run.err}', isNot(contains(secret)));
    }
  });

  test('it sends a secret key over https only', () async {
    for (final url in [
      'http://api.example.com',
      'https://user:password@api.example.com',
      'https://api.example.com?a=b',
      'api.example.com',
      'https://api.example.com/v1',
    ]) {
      await refuses(['upload-symbols', '--api-url', url], '--api-url');
    }
  });

  test('it refuses a deadline and a platform it does not know', () async {
    await refuses(['upload-symbols', '--timeout', '0'], '--timeout');
    await refuses(['upload-symbols', '--platform', 'web'], 'platform');
    await refuses(const [], 'Name a command.');
  });

  test('--help shows the options', () async {
    for (final arguments in [
      ['--help'],
      ['upload-symbols', '--help'],
    ]) {
      final run = await app.run(arguments);
      expect(run.exitCode, 0);
      expect(run.out, contains('--accept-missing'));
    }
  });
}
