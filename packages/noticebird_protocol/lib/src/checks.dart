import 'protocol_exception.dart';
import 'types.dart';

// The checks the wire's value types share. Not exported: each type offers its
// own `check`, and the event's and the report's `toJson` run them all.

/// Refuses [value] at [path] unless it holds 1 to [maxLength] characters and
/// matches [pattern].
void checkText(
  String value,
  String path, {
  required int maxLength,
  RegExp? pattern,
}) {
  if (value.isEmpty ||
      value.length > maxLength ||
      (pattern != null && !pattern.hasMatch(value))) {
    throw ProtocolException(
      ProtocolViolation.invalidValue,
      path,
      'Invalid string value',
    );
  }
}

/// Refuses [tags] at [path] unless each is a tag value ([isTagValue]). Their
/// number needs no check: a map holds each [AllowedTag] once at most.
void checkTags(Map<AllowedTag, TagScalar> tags, String path) {
  for (final MapEntry(:key, :value) in tags.entries) {
    if (isTagValue(value)) continue;
    final (violation, message) = switch (value) {
      String() => (
        ProtocolViolation.oversized,
        'Tag string exceeds $maxTagValueLength characters',
      ),
      num() => (ProtocolViolation.invalidValue, 'Tag numbers must be finite'),
      _ => (ProtocolViolation.invalidType, 'Tag value must be a scalar'),
    };
    throw ProtocolException(violation, '$path.${key.name}', message);
  }
}

/// A UUID of version 4 in lower case.
final uuidV4Pattern = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

/// Whether [value] is a UTC timestamp with at most six fraction digits
/// (`2026-10-29T14:03:12.418Z`), naming a moment that exists: no 13th month,
/// no 25th hour.
bool isUtcTimestamp(String value) {
  final match = _utcTimestamp.firstMatch(value);
  if (match == null) return false;
  final parsed = DateTime.tryParse(value);
  if (parsed == null) return false;
  final fields = [for (var i = 1; i <= 6; i++) int.parse(match[i]!)];
  return parsed.year == fields[0] &&
      parsed.month == fields[1] &&
      parsed.day == fields[2] &&
      parsed.hour == fields[3] &&
      parsed.minute == fields[4] &&
      parsed.second == fields[5];
}

final _utcTimestamp = RegExp(
  r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(\.\d{1,6})?Z$',
);
