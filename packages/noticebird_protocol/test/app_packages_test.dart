// The packages of the app's own code (schema 8): `exception.appPackages`, the
// whole list the app declared, absent when it declared none.

import 'package:noticebird_protocol/noticebird_protocol.dart';
import 'package:test/test.dart';

import 'support/crash_events.dart';

void main() {
  CrashException exception(
    List<String>? appPackages, {
    String stackTrace = '#0 SyncWriter.push (package:app_sync/a.dart:88:5)',
  }) => CrashException(
    type: 'SyncRefused',
    sanitizedMessage: 'Refused',
    stackTrace: stackTrace,
    appPackages: appPackages,
  );

  void refused(List<String> packages, ProtocolViolation violation) {
    expectRefused(
      v8Event(exception: exception(packages)),
      violation,
      r'$.exception.appPackages',
    );
  }

  test('the packages are written in the exception, as they were declared', () {
    expect(
      v8Event(exception: exception(['app', 'app_sync'])).toJson()['exception'],
      {
        'type': 'SyncRefused',
        'sanitizedMessage': 'Refused',
        'stackTrace': '#0 SyncWriter.push (package:app_sync/a.dart:88:5)',
        'appPackages': ['app', 'app_sync'],
      },
    );
  });

  test('an app that declared none writes no list', () {
    expect(
      v8Event(exception: exception(null)).toJson()['exception'],
      isNot(contains('appPackages')),
    );
  });

  test('a package the stack does not name stays in the list', () {
    final json = v8Event(exception: exception(['elsewhere'])).toJson();
    expect((json['exception']! as Map)['appPackages'], ['elsewhere']);
  });

  test('there are 1 to 16 of them', () {
    List<String> names(int count) => [
      for (var i = 0; i < count; i++) 'p${'$i'.padLeft(2, '0')}',
    ];
    v8Event(exception: exception(names(1))).toJson();
    v8Event(exception: exception(names(16))).toJson();
    refused(const [], ProtocolViolation.invalidValue);
    refused(names(17), ProtocolViolation.oversized);
  });

  test('they are sorted, and each is there once', () {
    refused(const ['b', 'a'], ProtocolViolation.invalidValue);
    refused(const ['a', 'a'], ProtocolViolation.invalidValue);
    // By code unit: a capital comes before `_`, and `_` before a small letter.
    v8Event(exception: exception(const ['App', '_app', 'app'])).toJson();
    refused(const ['app', 'App'], ProtocolViolation.invalidValue);
  });

  test('a name is a package\'s, of at most 64 characters', () {
    for (final name in ['app', '_app', 'App2', 'com.example.app', 'a' * 64]) {
      expect(
        CrashException.appPackagePattern.hasMatch(name),
        isTrue,
        reason: name,
      );
      v8Event(exception: exception([name])).toJson();
    }
    for (final name in [
      '',
      'package:app',
      'app/',
      'my app',
      '2app',
      '.app',
      'my-app',
      'app\n',
      'a' * 65,
    ]) {
      expectRefused(
        v8Event(exception: exception([name])),
        ProtocolViolation.invalidValue,
        r'$.exception.appPackages[]',
      );
    }
  });

  test('a native event has none: its images say what is the app\'s', () {
    expectRefused(
      v8Event(
        exception: exception(['app'], stackTrace: nativeStackTraceMarker),
        nativeCrash: metricKitCrash,
      ),
      ProtocolViolation.invalidValue,
      r'$.exception.appPackages',
    );
  });
}
