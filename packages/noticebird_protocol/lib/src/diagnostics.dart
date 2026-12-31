import 'dart:convert';

import 'checks.dart';
import 'protocol_exception.dart';

/// A diagnostics value: a [bool], a finite [num], or a [String] that is a UTC
/// timestamp, a UUID or a token without spaces. Never free text.
sealed class DiagnosticValue {
  const DiagnosticValue();

  Object get json;
}

final class DiagnosticScalar extends DiagnosticValue {
  const DiagnosticScalar(this.json);

  /// A [bool] or a finite [num].
  @override
  final Object json;
}

final class DiagnosticTimestamp extends DiagnosticValue {
  const DiagnosticTimestamp(this.json);

  /// A UTC timestamp with at most six fraction digits
  /// (`2026-10-29T14:03:12.418Z`), naming a moment that exists.
  @override
  final String json;
}

final class DiagnosticUuid extends DiagnosticValue {
  const DiagnosticUuid(this.json);

  /// A UUID of version 4 in lower case.
  @override
  final String json;
}

final class DiagnosticToken extends DiagnosticValue {
  const DiagnosticToken(this.json);

  /// A token, [DiagnosticGroups.tokenPattern].
  @override
  final String json;
}

/// The groups of diagnostics values a feedback report and a native crash
/// event carry (`diagnostics`): what the app says of its own state, by group
/// and key. Both take the same groups, types and limits, each within bytes of
/// its own (`FeedbackReport.maxDiagnosticsBytes`,
/// `CrashEvent.maxDiagnosticsBytes`).
abstract final class DiagnosticGroups {
  static const maxGroups = 16;

  /// The values one group holds at most.
  static const maxValues = 32;

  /// A group's name, and a value's key within its group.
  static final keyPattern = RegExp(r'^[a-z][a-zA-Z0-9_]{0,63}$');

  /// A token: 1–64 characters without spaces.
  static final tokenPattern = RegExp(r'^[A-Za-z0-9_.:+/-]{1,64}$');

  /// [groups] as typed diagnostics values, by the rules of [check] with
  /// [maxBytes].
  ///
  /// A value is a [bool], a finite [num], a UTC [DateTime] (a timestamp), or
  /// a [String] that is a lowercase UUID v4, a UTC timestamp, or a token
  /// ([tokenPattern]), typed in that order. Anything else is free text or
  /// no value of the wire, and refused with a [ProtocolException] whose path
  /// names it (`$.diagnostics.sync.note`): diagnostics are never shortened,
  /// so a refusal is the host's to fix.
  static Map<String, Map<String, DiagnosticValue>> build(
    Map<String, Map<String, Object?>> groups, {
    required int maxBytes,
  }) => _checked(
    groups,
    (value, path) => _checkedValue(_typed(value, path), path),
    maxBytes: maxBytes,
  );

  /// Refuses [groups] as a report or an event refuses them, with a
  /// [ProtocolException] at `$.diagnostics`: at most [maxGroups] groups of at
  /// most [maxValues] values, names and keys by [keyPattern], every value
  /// what its type says, and at most [maxBytes] bytes encoded.
  static void check(
    Map<String, Map<String, DiagnosticValue>> groups, {
    required int maxBytes,
  }) => _checked(groups, _checkedValue, maxBytes: maxBytes);

  /// [groups] as the wire's `diagnostics` object.
  static Map<String, Map<String, Object>> toJson(
    Map<String, Map<String, DiagnosticValue>> groups,
  ) => {
    for (final MapEntry(key: name, value: group) in groups.entries)
      name: {
        for (final MapEntry(:key, :value) in group.entries) key: value.json,
      },
  };

  /// The diagnostics of [groups], each value made by [value] from the one
  /// given at its path: the number of groups and of values, the names and
  /// keys, then the encoded size.
  static Map<String, Map<String, DiagnosticValue>> _checked<T>(
    Map<String, Map<String, T>> groups,
    DiagnosticValue Function(T value, String path) value, {
    required int maxBytes,
  }) {
    if (groups.length > maxGroups) {
      throw const ProtocolException(
        ProtocolViolation.oversized,
        r'$.diagnostics',
        'Maximum is $maxGroups groups',
      );
    }
    final result = <String, Map<String, DiagnosticValue>>{};
    for (final MapEntry(key: name, value: group) in groups.entries) {
      final groupPath = '\$.diagnostics.$name';
      _checkKey(name, groupPath);
      if (group.length > maxValues) {
        throw ProtocolException(
          ProtocolViolation.oversized,
          groupPath,
          'Maximum is $maxValues values',
        );
      }
      final values = <String, DiagnosticValue>{};
      for (final MapEntry(:key, value: item) in group.entries) {
        final path = '$groupPath.$key';
        _checkKey(key, path);
        values[key] = value(item, path);
      }
      result[name] = Map.unmodifiable(values);
    }
    if (utf8.encode(jsonEncode(toJson(result))).length > maxBytes) {
      throw ProtocolException(
        ProtocolViolation.oversized,
        r'$.diagnostics',
        'Diagnostics exceed $maxBytes bytes',
      );
    }
    return Map.unmodifiable(result);
  }

  static void _checkKey(String key, String path) {
    if (!keyPattern.hasMatch(key)) {
      throw ProtocolException(
        ProtocolViolation.invalidValue,
        path,
        'Invalid diagnostics key',
      );
    }
  }

  /// [value] as the diagnostics value of its type, checked after.
  static DiagnosticValue _typed(Object? value, String path) => switch (value) {
    bool() || num() => DiagnosticScalar(value as Object),
    DateTime(isUtc: true) => DiagnosticTimestamp(value.toIso8601String()),
    DateTime() => throw ProtocolException(
      ProtocolViolation.invalidValue,
      path,
      'Expected a UTC moment',
    ),
    String() =>
      _typedString(value) ??
          (throw ProtocolException(
            ProtocolViolation.invalidValue,
            path,
            'A diagnostics value is never free text',
          )),
    _ => throw ProtocolException(
      ProtocolViolation.invalidType,
      path,
      'Expected a boolean, a number or a string',
    ),
  };

  /// [value] typed as a UUID v4, a UTC timestamp or a token, in that order,
  /// or null where it is free text.
  static DiagnosticValue? _typedString(String value) {
    if (uuidV4Pattern.hasMatch(value)) return DiagnosticUuid(value);
    if (isUtcTimestamp(value)) return DiagnosticTimestamp(value);
    if (tokenPattern.hasMatch(value)) return DiagnosticToken(value);
    return null;
  }

  /// [value] at [path], refused unless its [DiagnosticValue.json] is what its
  /// type says: a host may build one itself.
  static DiagnosticValue _checkedValue(DiagnosticValue value, String path) {
    final (holds, expected) = switch (value) {
      DiagnosticScalar(:final json) => switch (json) {
        bool() => (true, ''),
        num() => (json.isFinite, 'Expected a finite number'),
        _ => throw ProtocolException(
          ProtocolViolation.invalidType,
          path,
          'Expected a boolean, a number or a string',
        ),
      },
      DiagnosticTimestamp(:final json) => (
        isUtcTimestamp(json),
        'Expected UTC timestamp',
      ),
      DiagnosticUuid(:final json) => (
        uuidV4Pattern.hasMatch(json),
        'Expected a UUID v4',
      ),
      DiagnosticToken(:final json) => (
        tokenPattern.hasMatch(json),
        'A diagnostics value is never free text',
      ),
    };
    if (!holds) {
      throw ProtocolException(ProtocolViolation.invalidValue, path, expected);
    }
    return value;
  }
}
