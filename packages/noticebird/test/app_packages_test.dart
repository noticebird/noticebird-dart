import 'package:noticebird/noticebird.dart';
import 'package:noticebird/src/protocol/host_mistakes.dart';
import 'package:noticebird/testing.dart';
import 'package:test/test.dart';

/// The packages an app declares as its own code ([NoticebirdConfig.appPackages])
/// reach every Dart event, whole.
void main() {
  tearDown(() => debugHostMistakesThrow = isDebugBuild);

  NoticebirdConfig config(Set<String>? appPackages) => NoticebirdConfig(
    privacyProfile: CrashPrivacyProfile.privacyDefault,
    app: NoticebirdRecorder.app,
    platform: NoticebirdRecorder.platform,
    appPackages: appPackages,
  );

  /// What the event of an error in `package:app` says of [appPackages].
  Future<Object?> sent(Set<String>? appPackages) async {
    final transport = RecordingCrashTransport();
    await NoticebirdClient(
      config: config(appPackages),
      transport: transport,
    ).captureException(
      StateError('failed'),
      StackTrace.fromString('#0 A.b (package:app/a.dart:1:1)'),
    );
    return (transport.events.single['exception']! as Map)['appPackages'];
  }

  test('an event names them all, sorted, those not in its trace too', () async {
    expect(await sent({'app_ui', 'app', 'app_sync'}), [
      'app',
      'app_sync',
      'app_ui',
    ]);
  });

  test('an app that names none declares nothing', () async {
    expect(await sent(null), isNull);
    expect(await sent({}), isNull);
  });

  const mistakes = <String, Set<String>>{
    'a package with its scheme': {'app', 'package:app_ui/'},
    'a name with a dash': {'app', 'app-ui'},
    'an empty name': {'app', ''},
    'a name with a phone number': {'app', 'app_31612345678'},
    'a name with an IPv4 address': {'app', 'app.10.0.0.1'},
    'a name that ends in bearer': {'app', 'app_bearer'},
  };
  for (final MapEntry(key: what, value: names) in mistakes.entries) {
    test('$what throws in a debug build, and is left out of a release '
        'build', () async {
      debugHostMistakesThrow = true;
      expect(
        () => config(names),
        throwsA(
          isA<ArgumentError>()
              .having((error) => error.name, 'name', 'appPackages')
              .having((error) => error.invalidValue, 'value', names.last),
        ),
      );
      debugHostMistakesThrow = false;
      expect(await sent(names), ['app']);
    });
  }

  test('a name that only holds a credential word is a name', () async {
    debugHostMistakesThrow = true;
    expect(await sent({'app_token', 'password_input'}), [
      'app_token',
      'password_input',
    ]);
  });

  test('without a good name left, nothing is declared', () async {
    debugHostMistakesThrow = false;
    expect(await sent({'package:app'}), isNull);
  });

  test('past 16 names it throws in a debug build, and a release build keeps '
      'the first 16 given', () async {
    final names = {
      for (var i = 0; i < 17; i++) 'p${'${20 - i}'.padLeft(2, '0')}',
    };
    debugHostMistakesThrow = true;
    expect(() => config(names), throwsArgumentError);
    debugHostMistakesThrow = false;
    expect(await sent(names), names.take(16).toList()..sort());
  });
}
