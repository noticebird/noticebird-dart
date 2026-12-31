// The work the redaction does on a long text is bounded whatever its shape,
// and the end of what it reads shows no part of a value.

import 'dart:math';

import 'package:noticebird/noticebird.dart';
import 'package:noticebird/src/protocol/text_sanitizer.dart';
import 'package:test/test.dart';

/// How much of a text is read for a value of [maxLength].
int _readLength(int maxLength) => 2 * maxLength + 1000;

String _repeated(String part, int length) =>
    (part * (length ~/ part.length + 1)).substring(0, length);

void main() {
  /// Texts of any length whose shape makes a pattern start over at every
  /// character, or leaves it much to look back on.
  final shapes = <String, String Function(int length)>{
    'Base64': (length) => _repeated('QWxhZGRpbjpvcGVuU2VzYW1l/0+', length),
    'one long word': (length) => _repeated('a', length),
    'dotted words': (length) => _repeated('a.b-c+', length),
    'at signs': (length) => _repeated('a@', length),
    'starts of tokens': (length) => _repeated('eyJ', length),
    'digits': (length) => _repeated('1234567890', length),
    'spaced digits': (length) => _repeated('1 (', length),
    'spaces after a credential word': (length) => 'token${' ' * length}x',
    'quotes': (length) => 'token ${_repeated('"', length)}',
    'credential words in quotes': (length) => _repeated('token "', length),
    'escaped quotes': (length) => 'token="${_repeated(r'\"', length)}',
    'apostrophes in a word': (length) => "token a${"'" * length}!@",
    'punctuation in a word': (length) => 'token for a${'(' * length}a',
    'JSON without spaces': (length) =>
        _repeated('{"id":12,"token":"abc","mail":"a@b.co"},', length),
    'credential words': (length) => _repeated('token ', length),
    'credential words in one': (length) => _repeated('token', length),
    'assignments': (length) => _repeated('token=', length),
    'keys in quotes': (length) => _repeated('token":', length),
    'keys without a value': (length) => _repeated('token: password=', length),
    'schemes': (length) => 'token: ${_repeated('basic ', length)}',
    'starts of URLs': (length) => _repeated('://a', length),
    'keys in quotes and words': (length) => _repeated('"token": a, ', length),
    'maps without an end': (length) => _repeated('token:{a ', length),
    'maps in maps': (length) => 'token: ${_repeated('{a:', length)}',
    'prose after a key': (length) => _repeated('token: token is ', length),
    'spaces after a key': (length) => 'token:${' ' * length}token is',
    'spaces after a key in quotes': (length) => '"token": a${' ' * length}b',
    'equals signs': (length) => 'token${'=' * length} x',
    'source locations': (length) => 'token for ${_repeated('.js:1', length)}%',
    'prose': (length) => _repeated('the token is abc123, it said; ', length),
  };

  for (final MapEntry(key: name, value: shape) in shapes.entries) {
    test('the time $name take grows with their length, not its square', () {
      int micros(String text) {
        var best = 1 << 62;
        for (var run = 0; run < 5; run++) {
          final watch = Stopwatch()..start();
          redactCrashText(text);
          best = min(best, watch.elapsedMicroseconds);
        }
        return best;
      }

      final short = shape(6000);
      final long = shape(48000);
      micros(short);
      // Eight times the text: in proportion 8 times the work, by the square
      // 64 times. Below a millisecond only the clock is measured.
      expect(micros(long), lessThan(30 * max(micros(short), 200)));
    });

    test('of $name past what is read nothing changes the result', () {
      for (final maxLength in [100, 512]) {
        final start = shape(_readLength(maxLength));
        final result = sanitizeCrashText('${start}x', maxLength: maxLength);
        expect(result.length, lessThanOrEqualTo(maxLength));
        for (final tail in ['abc123', '"}, token: abc', 'y' * 1000000]) {
          expect(
            sanitizeCrashText('$start$tail', maxLength: maxLength),
            result,
          );
        }
      }
    });
  }

  group('what is read ends inside a value, and no part of it stays:', () {
    // `zq` stands in every part of a value that says anything.
    for (final (text, part) in [
      ('mail zqperson.zq+zq@example.com now', 'zq'),
      ('session eyJzq0zq.eyJzq1zq.zq2zq now', 'zq'),
      ('session eyJzq0zq.zq1zq.zq2zq now', 'zq'),
      ('row 7d3f1c2a-9b4e-4f6a-8c1d-2e3f4a5b6c7d now', '7d'),
      ('call +31 6 1234 5678 now', '31'),
      ('host 10.20.30.40 now', '10.'),
      ('token zqabcdef now', 'zq'),
      ('Bearer zqabcdef now', 'zq'),
      ('token is zqabcdef now', 'zq'),
      ('password set to zqab!cd12 now', 'zq'),
      ('password for bob is zqab,cd12 now', 'zq'),
      ('password: "zqab zqcd zqef" now', 'zq'),
      (r'password is \"zqab zqcd zqef\" now', 'zq'),
      (r'password "zq\"ab zqcd" now', 'zq'),
      ("secret 'zqab zqcd' now", 'zq'),
      ('Authorization: Basic zqabcdef now', 'zq'),
      ('{"id":1,"password":"zqab zqcd","name":"x"}', 'zq'),
      ('{"id":1,"password":"zqabcdef","name":"x"}', 'zq'),
      ('glucose: zq5.4 zqmmol now', 'zq'),
      ('open postgres://zqbob:zqp!ss@db/x now', 'zq'),
      ('Authorization: Basic\nPassword: zqabcdef now', 'zq'),
      ('password set to "zqab zqcd" now', 'zq'),
      ('{"password": zq!zq#zq, "a":1}', 'zq'),
      ('{"password": zqabcdef }', 'zq'),
      ('{"password": {"value": "zqab zqcd"}}', 'zq'),
      ('Invalid token: password is zq1ab!cd', 'zq'),
    ]) {
      test(text, () {
        const maxLength = 512;
        // Taken out whole, so the end of what is read is in the result.
        final taken = 'secret=${'x' * 1650} ';
        for (var offset = 0; offset <= text.length; offset++) {
          final fill = _readLength(maxLength) - taken.length - offset;
          for (final filler in [
            'xxxx, ' * (fill ~/ 6) + ' ' * (fill % 6),
            ' ' * fill,
          ]) {
            final cut = sanitizeCrashText(
              '$taken$filler$text and more',
              maxLength: maxLength,
            );
            expect(cut.length, lessThan(maxLength));
            expect(cut, isNot(contains(part)), reason: '$offset: $cut');
            for (final pattern in PrivacyPatterns.all) {
              expect(
                RegExp(pattern, caseSensitive: false).hasMatch(cut),
                isFalse,
                reason: '$offset: $cut',
              );
            }
          }
        }
      });
    }
  });

  group('what a reader sees of a long text', () {
    test('its start, up to the maximum', () {
      final text = 'The list could not be saved. ' * 5000;
      expect(sanitizeCrashText(text, maxLength: 512), text.substring(0, 512));
    });

    test('the words before and after a value that is taken out', () {
      final text = 'token ${'x' * 800} was refused. ${'More words. ' * 500}';
      expect(
        sanitizeCrashText(text, maxLength: 512),
        startsWith('token [REDACTED] was refused. More words.'),
      );
    });

    test('the words before a blob that goes on past what is read', () {
      expect(
        sanitizeCrashText('Bad image: ${'iVBORw0KGgo' * 9000}', maxLength: 512),
        'Bad image: [REDACTED]',
      );
      expect(sanitizeCrashText('a' * 90000, maxLength: 512), '[REDACTED]');
    });

    test('an error body without spaces, up to the maximum', () {
      final body = '{"error":"invalid_grant","items":[1,2,3]},' * 2000;
      expect(sanitizeCrashText(body, maxLength: 512), body.substring(0, 512));
    });
  });

  test('a tag, a grouping key, a breadcrumb and an image name are read as '
      'far', () {
    final long = 'iVBORw0KGgo' * 9000;
    expect(sanitizeTagValue('Bad $long'), 'Bad [REDACTED]');
    expect(sanitizeGroupingKey(['Bad $long']), ['Bad [REDACTED]']);
    final (:step, :detailsDropped) = sanitizeBreadcrumb(
      TypedBreadcrumb(at: DateTime.utc(2026), message: 'Bad $long'),
      strict: false,
    );
    expect(step!.message, 'Bad [REDACTED]');
    expect(detailsDropped, 1, reason: 'the message lost its end');
    expect(
      sanitizeCrashText(
        long,
        maxLength: NativeImage.maxNameLength,
        replacement: 'redacted',
      ),
      'redacted',
    );
  });
}
