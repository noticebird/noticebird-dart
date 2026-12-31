// The diagnostics of a crash event (schema 8): a feedback report's groups,
// types and limits, within bytes of their own.

import 'package:noticebird_protocol/noticebird_protocol.dart';
import 'package:test/test.dart';

import 'support/crash_events.dart';
import 'support/feedback_reports.dart' show diagnosticsOf;

void main() {
  Map<String, Map<String, DiagnosticValue>> built(
    Map<String, Map<String, Object?>> groups,
  ) => DiagnosticGroups.build(groups, maxBytes: CrashEvent.maxDiagnosticsBytes);

  test('the groups are written as their values', () {
    final event = nativeEvent(
      metricKitCrash,
      built({
        'sync': {
          'pending': 3,
          'online': false,
          'lastPullAt': DateTime.utc(2026, 7, 11, 10, 14),
          'space': '0b6a4f1e-1c2d-4e3f-8a9b-0c1d2e3f4a5b',
        },
        'subscription': {'tier': 'premium'},
      }),
    );
    expect(event.toJson()['diagnostics'], {
      'sync': {
        'pending': 3,
        'online': false,
        'lastPullAt': '2026-07-11T10:14:00.000Z',
        'space': '0b6a4f1e-1c2d-4e3f-8a9b-0c1d2e3f4a5b',
      },
      'subscription': {'tier': 'premium'},
    });
  });

  test('a Dart event carries them as a native one does', () {
    const groups = {
      'sync': {'pending': DiagnosticScalar(3)},
    };
    for (final event in [
      v8Event(diagnostics: groups),
      nativeEvent(metricKitCrash, groups),
    ]) {
      expect(event.toJson()['diagnostics'], {
        'sync': {'pending': 3},
      });
    }
  });

  test('an event without a group carries none', () {
    for (final event in [
      v8Event(diagnostics: const {}),
      nativeEvent(metricKitCrash, const {}),
    ]) {
      expectRefused(event, ProtocolViolation.invalidValue, r'$.diagnostics');
    }
  });

  test('they take at most 4 KiB, a quarter of a report\'s', () {
    expect(CrashEvent.maxDiagnosticsBytes, 4096);
    final atLimit = built(diagnosticsOf(4096));
    nativeEvent(metricKitCrash, atLimit).toJson();
    expectRefused(
      nativeEvent(metricKitCrash, {
        ...atLimit,
        'more': const {'v': DiagnosticScalar(1)},
      }),
      ProtocolViolation.oversized,
      r'$.diagnostics',
    );
    expect(
      () => built(diagnosticsOf(4097)),
      refusedWith(ProtocolViolation.oversized, r'$.diagnostics'),
    );
  });

  test('a value that is not what its type says is refused at its place', () {
    for (final value in const <DiagnosticValue>[
      DiagnosticToken('the sync of Anna failed'),
      DiagnosticScalar(double.infinity),
      DiagnosticTimestamp('2026-13-29T14:03:12Z'),
      DiagnosticUuid('not-a-uuid'),
    ]) {
      expectRefused(
        nativeEvent(metricKitCrash, {
          'sync': {'note': value},
        }),
        ProtocolViolation.invalidValue,
        r'$.diagnostics.sync.note',
      );
    }
  });

  test('the counts and the keys are a report\'s', () {
    const value = DiagnosticScalar(1);
    expectRefused(
      nativeEvent(metricKitCrash, {
        for (var i = 0; i <= DiagnosticGroups.maxGroups; i++) 'g$i': {},
      }),
      ProtocolViolation.oversized,
      r'$.diagnostics',
    );
    expectRefused(
      nativeEvent(metricKitCrash, {
        'sync': {
          for (var i = 0; i <= DiagnosticGroups.maxValues; i++) 'v$i': value,
        },
      }),
      ProtocolViolation.oversized,
      r'$.diagnostics.sync',
    );
    expectRefused(
      nativeEvent(metricKitCrash, const {
        'sync': {'anna@example.com': value},
      }),
      ProtocolViolation.invalidValue,
      r'$.diagnostics.sync.anna@example.com',
    );
  });
}
