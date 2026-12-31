import 'dart:convert';

import 'package:noticebird_protocol/noticebird_protocol.dart';

/// The name of the diagnostics group in which the client notes what it left
/// out of a feedback report or a crash event ([sanitizeDiagnostics]). A
/// host's group of that name is left out.
const clientNoteGroup = 'noticebird';

/// How many values were left out, in the group [clientNoteGroup].
const _droppedValues = 'dropped_values';

/// [context] and then [host], the diagnostics groups of a feedback report or
/// a crash event, as values it takes within [maxBytes], with what was left
/// out noted in the group [clientNoteGroup] together with [notes].
///
/// Nothing a host passes refuses a report; what the report's rules refuse
/// is left out and counted (`dropped_values` in the note):
///
/// - a group whose name is no key ([DiagnosticGroups.keyPattern]), that
///   repeats a name taken before it ([context] comes first), or is named
///   [clientNoteGroup];
/// - the groups past [DiagnosticGroups.maxGroups], one group's room
///   kept for the note, and the values of a group past
///   [DiagnosticGroups.maxValues];
/// - a value whose key is no key, and a value the report does not take: free
///   text, a map, a list, a number that is not finite;
/// - the last groups, until the whole fits [maxBytes].
///
/// An [Enum] is sent as its name and a [DateTime] in UTC; every other value
/// as [DiagnosticGroups.build] types it.
///
/// [notes] are the client's own values for the note group (a dropped
/// screenshot, when the moment was taken). [droppedBefore] is what the
/// client left out of the report elsewhere (its trail's values and steps),
/// counted in `dropped_values` too. [dropped] is told how many values were
/// left out, [droppedBefore] included.
Map<String, Map<String, DiagnosticValue>> sanitizeDiagnostics({
  Map<String, Map<String, Object?>> context = const {},
  Map<String, Map<String, Object?>> host = const {},
  Map<String, Object> notes = const {},
  int droppedBefore = 0,
  required int maxBytes,
  void Function(int dropped)? dropped,
}) {
  var droppedValues = droppedBefore;
  final groups = <String, Map<String, DiagnosticValue>>{};
  // What the groups take at least. Past [maxBytes] every later group goes,
  // so its values are counted without being read: this runs on the app's
  // main thread, for a native crash up to twice a second.
  var bytes = 0;
  for (final source in [context, host]) {
    for (final MapEntry(key: name, value: values) in source.entries) {
      if (bytes > maxBytes ||
          name == clientNoteGroup ||
          groups.containsKey(name) ||
          !DiagnosticGroups.keyPattern.hasMatch(name) ||
          groups.length >= DiagnosticGroups.maxGroups - 1) {
        droppedValues += values.length;
        continue;
      }
      final group = <String, DiagnosticValue>{};
      for (final MapEntry(:key, :value) in values.entries) {
        final typed = group.length < DiagnosticGroups.maxValues
            ? _typed(name, key, value, maxBytes)
            : null;
        if (typed == null) {
          droppedValues++;
        } else {
          group[key] = typed;
        }
      }
      if (group.isEmpty) continue;
      groups[name] = group;
      bytes += jsonEncode({
        for (final MapEntry(:key, :value) in group.entries) key: value.json,
      }).length;
    }
  }

  Map<String, Map<String, DiagnosticValue>> withNote() {
    final note = <String, Object>{
      ...notes,
      if (droppedValues > 0) _droppedValues: droppedValues,
    };
    return {
      ...groups,
      if (note.isNotEmpty)
        clientNoteGroup: {
          for (final MapEntry(:key, :value) in note.entries)
            key: _typed(clientNoteGroup, key, value, maxBytes)!,
        },
    };
  }

  for (;;) {
    final result = withNote();
    try {
      final built = DiagnosticGroups.build({
        for (final MapEntry(key: name, value: group) in result.entries)
          name: {
            for (final MapEntry(:key, :value) in group.entries) key: value.json,
          },
      }, maxBytes: maxBytes);
      dropped?.call(droppedValues);
      return built;
    } on ProtocolException {
      if (groups.isEmpty) {
        // The note alone never outgrows the limit; nothing else is left.
        dropped?.call(droppedValues);
        return const {};
      }
      final last = groups.keys.last;
      droppedValues += groups.remove(last)!.length;
    }
  }
}

/// [stored], the groups [sanitizeDiagnostics] made, as the values a crash
/// event takes, by the same rules again: what does not pass is left out and
/// counted with what was left out then. A collector kept them, or the event
/// was too large with them.
///
/// [tooLarge] is what such an event goes without: its groups
/// (`diagnostics_dropped` in the note, their values counted) and its `extra`
/// (`extra_dropped`).
Map<String, Map<String, DiagnosticValue>> restoreDiagnostics(
  Map<String, Map<String, Object?>> stored, {
  ({bool diagnostics, bool extra}) tooLarge = (
    diagnostics: false,
    extra: false,
  ),
  required int maxBytes,
}) {
  final groups = {...stored}..remove(clientNoteGroup);
  final droppedBefore = switch (stored[clientNoteGroup]?[_droppedValues]) {
    final int count when count > 0 => count,
    _ => 0,
  };
  return sanitizeDiagnostics(
    host: tooLarge.diagnostics ? const {} : groups,
    notes: {
      if (tooLarge.extra) 'extra_dropped': 'too_large',
      if (tooLarge.diagnostics) 'diagnostics_dropped': 'too_large',
    },
    droppedBefore: tooLarge.diagnostics
        ? groups.values.fold(droppedBefore, (sum, group) => sum + group.length)
        : droppedBefore,
    maxBytes: maxBytes,
  );
}

/// [value] under [key] of the group [name] as a value the report takes, or
/// `null` when it takes none.
DiagnosticValue? _typed(String name, String key, Object? value, int maxBytes) {
  final converted = switch (value) {
    Enum() => value.name,
    DateTime() => value.toUtc(),
    _ => value,
  };
  try {
    return DiagnosticGroups.build({
      name: {key: converted},
    }, maxBytes: maxBytes)[name]![key];
  } on ProtocolException {
    return null;
  }
}
