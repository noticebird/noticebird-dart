// What the redaction of technical text keeps of prose about credentials, and
// that a credential itself still goes, whatever words stand before it.

import 'package:noticebird/noticebird.dart';
import 'package:noticebird/src/protocol/text_sanitizer.dart';
import 'package:test/test.dart';

void main() {
  final patterns = [
    for (final source in PrivacyPatterns.all)
      RegExp(source, caseSensitive: false),
  ];

  /// Whether a pattern of the protocol reads a match in [text], or in [text]
  /// and a value after it, however that starts.
  bool matches(String text) => patterns.any(
    (pattern) =>
        pattern.hasMatch(text) ||
        pattern.hasMatch('$text\nnext') ||
        pattern.hasMatch('$text\n: next') ||
        pattern.hasMatch('$text\n=next'),
  );

  group('prose about a credential stays as it is', () {
    for (final text in [
      '[firebase_messaging/apns-token-not-set] APNS token has not been '
          'received on the device yet. Please ensure the APNS token is '
          'available before calling `getAPNSToken()`.',
      'token expired',
      'Token expired!',
      'secret not found',
      'password required',
      'api_key missing',
      'API key missing',
      'authorization failed',
      'Authorization header missing',
      'authorization token is invalid',
      'invalid token for user',
      'The refresh token was revoked, sign in again.',
      "The token doesn't match",
      'the password is incorrect (attempt 3 of 5)',
      'password must be at least 12 characters',
      'token missing/expired',
      'token is null',
      'token - expired',
      'password is correct',
      'refreshToken | retry: 1',
      'token refresh failed: SocketException: Connection refused',
      'token refresh failed: OAuth2Exception (401)',
      'token rejected at package:app/src/auth2.dart:12:5',
      'token refused by https://api.example.com/v1/lists',
      'Tokenizer error in tokens.json',
      'no value for "token": check the settings',
      'token rejected ("not found")',
      'the token of http://a.nl:8080/@bob',
      'token refused by HTTP/1.1 at 10:05:12Z, 0x80090030 on iPhone15,2',
      // Names in quotes say where it broke.
      "token refresh failed: type 'Null' is not a subtype of type 'String' in "
          'type cast',
      'column refresh_token of relation "sessions" does not exist',
      'null value in column "token" of relation "devices" violates not-null '
          'constraint',
      "Could not find the 'push_token' column of 'devices' in the schema cache",
      'Token refresh failed in AuthBloc (state "Authenticated")',
      'Password reset failed in ResetPasswordCubit (status "submitting")',
      "API key missing for flavor 'staging'",
      'Token refreshed from "SessionBloc" after close',
      'Token refreshed with "AuthInterceptor"',
      'Token refreshed by AuthBloc: "socket closed"',
      'Token renewed as "SessionBloc"',
      'Refreshed the token from "SessionBloc"',
      'Token refreshed, going to "HomePage"',
      'Refreshed the token, going back to "/settings/account"',
      'token of relation: "sessions" missing',
      'token stored as "auth_sessions"',
      'password authentication failed for user "postgres" (SQLSTATE 28P01)',
      "Bad state: Cannot add token after calling close in 'SessionCubit'",
      "NoSuchMethodError: The getter 'token' was called on null.",
      "LateInitializationError: Field '_token' has not been initialized.",
      'Secret not found for key "stripe" in vault "production"',
      'ID token missing for audience "web-client", null, null',
      'OAuth2Exception: refresh token rejected by "accounts"',
      'token received from "sessions"',
      'token refresh failed, message: "No host specified in URI"',
      'FormatException: Invalid base64url string in token payload',
      'Token expired at /v1/session',
      '[firebase_auth/wrong-password] The password is invalid or the user does '
          'not have a password.',
      '[firebase_auth/id-token-revoked] The Firebase ID token has been revoked.',
      'JWT expired; unable to verify signature, token has invalid claims',
      'https://api.example.com?email=@x refused the token of the user',
      'token is niet beschikbaar',
      'het token ontbreekt',
      'de password reset is mislukt',
    ]) {
      test(text, () {
        expect(redactCrashText(text), text);
        expect(matches(text), isFalse);
      });
    }
  });

  group('a credential goes', () {
    for (final (text, redacted) in [
      ('token abc123', 'token [REDACTED]'),
      ('password hunter2', 'password [REDACTED]'),
      ('the password hunter', 'the password [REDACTED]'),
      ('password hunter is wrong', 'password [REDACTED] is wrong'),
      ('password expired!@#', 'password [REDACTED]'),
      ('token\nabc', 'token\n[REDACTED]'),
      ('API key abc', 'API key [REDACTED]'),
      ('token is abc123', 'token is [REDACTED]'),
      ('token is\nabc', 'token is\n[REDACTED]'),
      ('password is hunter', 'password is [REDACTED]'),
      ('password was: hunter2', 'password was: [REDACTED]'),
      ('password was: hunter', 'password was: [REDACTED]'),
      ('password - hunter', 'password - [REDACTED]'),
      ('password for bob is hunter2', 'password for bob is [REDACTED]'),
      ('password for bob is p@ss', 'password for bob is [REDACTED]'),
      ('token for the user abc123def', 'token for the user [REDACTED]'),
      ('token expired: abc123', 'token expired: [REDACTED]'),
      ('token changed to dXNlcjpwYXNz=', 'token changed to [REDACTED]'),
      ('password "correct horse battery"', 'password [REDACTED]'),
      ('password is "correct horse"!', 'password is [REDACTED]'),
      (r'password \"correct horse\"', 'password [REDACTED]'),
      ('token (abc)', 'token [REDACTED]'),
      ('token <abc> expired', 'token [REDACTED] expired'),
      ('Authorization Basic dXNlcjpwYXNz', 'Authorization Basic [REDACTED]'),
      ('authorization token abc', 'authorization token [REDACTED]'),
      ('authorization header abc', 'authorization header [REDACTED]'),
      ('access token value abc', 'access token value [REDACTED]'),
      ('secret my_password abc', 'secret [REDACTED] [REDACTED]'),
      (
        'wrong password: hunter2, token xyz',
        'wrong [REDACTED] token [REDACTED]',
      ),
      ('het token is abc', 'het token is [REDACTED]'),
      // The protocol's own patterns take the word with its value.
      ('Bearer eyJabc', '[REDACTED]'),
      ('Bearer token missing', '[REDACTED] missing'),
      ('token: null', '[REDACTED]'),
      // A key with a value of its own is never the value of the one before.
      ('authorization: Bearer \nx-api-key: abc123', '[REDACTED]'),
      ('Authorization: Basic\nPassword: hunter2', '[REDACTED]'),
      ('Authorization: Bearer token: abc123', '[REDACTED]'),
      ('auth_token = bearer\npassword = hunter2', 'auth_[REDACTED]'),
      ('api_key = my_token\npassword = hunter2', '[REDACTED]'),
      ('authorization: basic password: hunter2', '[REDACTED]'),
      ('token = secret\npassword => hunter2', '[REDACTED]'),
      ('API key: token = abc123', '[REDACTED]'),
      ('api_key => x-api-key: abc123', '[REDACTED]'),
      ('Invalid token: password: hunter2', 'Invalid [REDACTED]'),
      ('token: a,password: hunter2', '[REDACTED]'),
      ('{"token":"a","password": "hunter2"}', '{"[REDACTED]'),
      ('token=\npassword=hunter2', '[REDACTED]'),
      ('password "hunter two"', 'password [REDACTED]'),
      ('password set to "hunter two"', 'password set to [REDACTED]'),
      ('password provided ("hunter two")', 'password provided [REDACTED]'),
      ('password provided `hunter`', 'password provided [REDACTED]'),
      (
        'Incorrect API key provided: sk-abcdef. Find it at https://a.nl/keys.',
        'Incorrect API key provided: [REDACTED] Find it at https://a.nl/keys.',
      ),
      ('postgres://bob:p%40ss@db:5432/x', 'postgres://[REDACTED]@db:5432/x'),
      ('https://bob:hunter@host.nl/x', 'https://[REDACTED]@host.nl/x'),
      ('https://hunter@host.nl/x', 'https://[REDACTED]@host.nl/x'),
      ('{"password": hunter}', '{"[REDACTED]'),
      ('token":' * 20 + 'abc', '[REDACTED]'),
      ('postgres://bob:hun/ter@db/x', 'postgres://[REDACTED]@db/x'),
      ('password: "x, "token is abc123', '[REDACTED]token is [REDACTED]'),
      ('password manager', 'password [REDACTED]'),
      // What leads to words in quotes makes them the value.
      ('password provided "hunter"', 'password provided [REDACTED]'),
      ('password provided: "hunter two"', 'password provided: [REDACTED]'),
      ('password for bob is "hunter two"', 'password for bob is [REDACTED]'),
      ('password for bob: "hunter two"', 'password for bob: [REDACTED]'),
      ('password changed to: "hunter"', 'password changed to: [REDACTED]'),
      (
        'password changed from "hunter two" to "hunter three"',
        'password changed from [REDACTED] to [REDACTED]',
      ),
      (
        'password set by the admin to "hunter"',
        'password set by the admin to [REDACTED]',
      ),
      (
        'password for bob is now "hunter two"',
        'password for bob is now [REDACTED]',
      ),
      // A quote that is not closed on its line.
      ("password set to 'hunter\nnext", 'password set to [REDACTED]\nnext'),
      (
        'password: abc,token supplied "hunter two"',
        '[REDACTED],token supplied [REDACTED]',
      ),
      ('token refreshed to "abcdefghij"', 'token refreshed to [REDACTED]'),
      (
        'Token refreshed for bob: "hunter two"',
        'Token refreshed for bob: [REDACTED]',
      ),
      (
        'password for bob renewed as "hunter two"',
        'password for bob renewed as [REDACTED]',
      ),
      (
        'password changed and refreshed from "hunter two"',
        'password changed and refreshed from [REDACTED]',
      ),
      (
        'set password renewed with "hunter two"',
        'set password renewed with [REDACTED]',
      ),
      (
        'Refreshed the token to "abcdefghij"',
        'Refreshed the token to [REDACTED]',
      ),
      ('Renewed password to "hunter two"', 'Renewed password to [REDACTED]'),
      ('password given as "hunter two"', 'password given as [REDACTED]'),
      ('set the password to "hunter"', 'set the password to [REDACTED]'),
      ('Set the password to "hunter two"', 'Set the password to [REDACTED]'),
      ('SET PASSWORD TO "hunter"', 'SET PASSWORD TO [REDACTED]'),
      (
        'Updated password from "hunter" to "hunter two"',
        'Updated password from [REDACTED] to [REDACTED]',
      ),
      (
        '{"password": {"value": "hun}ter two"}, "a": 1}',
        '{"[REDACTED] "a": 1}',
      ),
      ('token: {"v": "zqod!{"', '[REDACTED]'),
      (r'{\"password\": {\"v\": \"hun}ter two\"}}', r'{\"[REDACTED]'),
      ('password {"a": {"b": {"c": {"d": "hunter"}}}}', 'password [REDACTED]'),
      (
        'wachtwoord: password gewijzigd naar "hunter"',
        'wachtwoord: password gewijzigd naar [REDACTED]',
      ),
      // Words in quotes that stay are read like any other.
      (
        'token refresh failed: "the password is hunter" in AuthBloc',
        'token refresh failed: "the password is [REDACTED] in AuthBloc',
      ),
      (
        'token refused, server said: \'no password hunter\'',
        'token refused, server said: \'no password [REDACTED]',
      ),
      (
        'token refresh failed "with secret hunter, retry"',
        'token refresh failed "with secret [REDACTED] retry"',
      ),
      ('token refused for "abc123def"', 'token refused for [REDACTED]'),
      // An assignment to prose about another credential ends before it.
      (
        'Invalid token: password is hunter2',
        'Invalid [REDACTED] password is [REDACTED]',
      ),
      (
        'Authorization: Basic\nPassword is hunter2',
        '[REDACTED]\nPassword is [REDACTED]',
      ),
      (
        'Authorization: Basic\npassword for bob is "hunter two"',
        '[REDACTED]\npassword for bob is [REDACTED]',
      ),
      (
        'authorization: Bearer token is abc123',
        '[REDACTED] token is [REDACTED]',
      ),
      ('token: secret expired abc123', '[REDACTED] secret expired [REDACTED]'),
      (
        'invalid token: token is expired by 5m',
        'invalid [REDACTED] token is expired by 5m',
      ),
      // A value that ends in a credential word is no prose, nor is one before
      // a word that says nothing of it.
      ('password: SuperSecret is wrong', '[REDACTED]'),
      ('token: refresh_token is abc123', '[REDACTED]'),
      ('password: secret and more', '[REDACTED]'),
      // An entry of a map under a key in quotes, its value without them.
      ('{"password": hunter }', '{"[REDACTED] }'),
      ('{"password": hunter\n}', '{"[REDACTED]\n}'),
      ('{"password": hunter , "a": 1}', '{"[REDACTED] , "a": 1}'),
      ('"password": hunter\n"x": 1', '"[REDACTED]\n"x": 1'),
      ('{"password": ${'hunter' * 50}}', '{"[REDACTED]'),
      ('{"password": zq![REDACTED]', '{"[REDACTED]'),
      ('{"password": hunter [REDACTED]', '{"[REDACTED] [REDACTED]'),
      // A map under a key goes whole.
      ('{"password": {"value": "hunter"}, "a": 1}', '{"[REDACTED] "a": 1}'),
      (
        '{\n  "password": {\n    "value": "hunter two"\n  }\n}',
        '{\n  "[REDACTED]\n}',
      ),
      (
        '{password: {old: {v: hunter}, new: hunter two}, a: 1}',
        '{[REDACTED] a: 1}',
      ),
      ('{"token": {"value": "hunter two', '{"[REDACTED]'),
      ('password {"value": "hunter two"} failed', 'password [REDACTED] failed'),
      ('api key is:glucose: 5.4 mmol', 'api key [REDACTED]'),
      ('password: "x, my token": "abc123 def" y', '[REDACTED] y'),
      ('token=abc and more', '[REDACTED] and more'),
      ('Authorization: Bearer abc.def', '[REDACTED]'),
      ('Authorization: Basic dXNlcjpwYXNz', '[REDACTED]'),
      ('password: "correct horse", next', '[REDACTED] next'),
      ('password => hunter', '[REDACTED]'),
      ('"password"=>"hunter"', '"[REDACTED]'),
      ('{"password":"hunter"}', '{"[REDACTED]'),
      (r'{\"api_key\": \"a b\"}', r'{\"[REDACTED]'),
      ('API key: abc', '[REDACTED]'),
      ('authorization: Bearer token abc', '[REDACTED]'),
      ('password: mytoken abc', '[REDACTED]'),
      ('token: glucose: 5.4 mmol', '[REDACTED]'),
      ('token is glucose: 5.4 mmol', 'token is [REDACTED]'),
      ('glucose: 5 token\nabc', '[REDACTED]\n[REDACTED]'),
      ('a refresh token:', 'a refresh [REDACTED]'),
    ]) {
      test(text, () {
        expect(redactCrashText(text), redacted);
        expect(redactCrashText(redacted), redacted);
        expect(matches(redacted), isFalse);
      });
    }
  });

  group('a credential word at the end keeps its letters', () {
    for (final (text, closed) in [
      ('op:deleteDeviceToken', 'op:deleteDeviceToken.'),
      ('Missing API_KEY', 'Missing API_KEY.'),
      ('header Bearer \n', 'header Bearer.'),
      ('no token.', 'no token.'),
    ]) {
      test('$text and no value after it reads as its secret', () {
        expect(redactCrashText(text), closed);
        expect(redactCrashText(closed), closed);
        expect(matches(closed), isFalse);
      });
    }

    test('at every length a cut can have', () {
      const text =
          'The bearer_x, the api-keys, the tokens and passwords; secrets, '
          'authorizations: a refreshToken';
      for (var length = 0; length <= text.length + 1; length++) {
        final cut = sanitizeCrashText(text, maxLength: length);
        expect(cut.length, lessThanOrEqualTo(length));
        expect(matches(cut), isFalse, reason: cut);
      }
    });
  });

  test('a cut leaves no part of a credential', () {
    const texts = [
      'password hunterhunter, retry',
      'the password for bob is hunter2hunter2',
      'password: "hunter hunter hunter"',
      'token is hunterhunterhunter',
    ];
    for (final text in texts) {
      for (var length = 0; length <= text.length + 12; length++) {
        final cut = sanitizeCrashText(text, maxLength: length);
        expect(cut, isNot(contains('hun')), reason: '$length');
        expect(matches(cut), isFalse, reason: cut);
      }
    }
  });

  test('a credential attached to a health measure without a value goes', () {
    expect(
      redactCrashText('token is abc123,glucose:'),
      'token is [REDACTED]glucose:',
    );
  });
}
