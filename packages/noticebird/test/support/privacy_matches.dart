import 'dart:convert';

import 'package:noticebird/noticebird.dart';

/// What [event], an event as the transport sent it, holds that the
/// protocol's [PrivacyPatterns] match in a field the client redacts: each
/// match, and each `extra` key or breadcrumb detail name that is a
/// [PrivacyViolation] on its own. Empty for an event the client redacted as
/// it should.
///
/// It reads an event the way the platform does on arrival:
///
/// - the message, the stack trace, the route template, tag values, the
///   grouping key, the dependency's name and code, native image names, frame
///   symbols and a termination's namespace together, a value a line, with
///   `extra` encoded as JSON after them, so that no two values form a match
///   either: a value ending in a credential word does not take the next one
///   as its secret. A health value is looked for in each value alone, as
///   the platform does (in the message and `extra`; here in all of them);
/// - a breadcrumb per entry: its message, its action, its category, and each
///   detail as one text ([TypedBreadcrumb.detailEntryText]).
///
/// The identity (`user`) and the diagnostics are sent as the host set them,
/// and not read.
List<String> privacyMatches(Map<String, dynamic> event) {
  final exception = event['exception'] as Map<String, dynamic>;
  final native = event['native'] as Map<String, dynamic>?;
  final technical = <Object?>[
    exception['sanitizedMessage'],
    exception['stackTrace'],
    event['routeTemplate'],
    ...?(event['tags'] as Map?)?.values,
    ...?event['groupingKey'] as List?,
    if (event['dependency'] case final Map dependency) ...[
      dependency['name'],
      dependency['code'],
    ],
    if (native != null) ...[
      for (final image in native['images'] as List? ?? const []) image['name'],
      for (final frame in native['frames'] as List? ?? const [])
        frame['symbol'],
      (native['termination'] as Map?)?['namespace'],
    ],
  ].whereType<String>().toList();
  final breadcrumbs = event['breadcrumbs'] as List? ?? const [];
  final entries = <Object?>[
    for (final crumb in breadcrumbs) ...[
      crumb['message'],
      crumb['action'],
      crumb['category'],
      for (final MapEntry(:key, :value)
          in (crumb['details'] as Map? ?? const {}).entries)
        TypedBreadcrumb.detailEntryText(key as String, value as Object),
    ],
  ].whereType<String>();
  final extra = event['extra'];
  return [
    for (final source in PrivacyPatterns.all)
      if (source != PrivacyPatterns.healthValue)
        ..._matches(source, '${technical.join('\n')}\n${jsonEncode(extra)}'),
    for (final value in technical.followedBy(_strings(extra)))
      ..._matches(PrivacyPatterns.healthValue, value),
    for (final entry in entries)
      for (final source in PrivacyPatterns.all) ..._matches(source, entry),
    ..._forbiddenKeys(extra),
    for (final crumb in breadcrumbs)
      for (final name in (crumb['details'] as Map? ?? const {}).keys)
        if (PrivacyPatterns.extraKeyViolation(name as String) != null) name,
  ];
}

Iterable<String> _matches(String source, String text) => RegExp(
  source,
  caseSensitive: false,
).allMatches(text).map((match) => match[0]!);

Iterable<String> _strings(Object? value) => switch (value) {
  String() => [value],
  List() => value.expand(_strings),
  Map() => value.values.expand(_strings),
  _ => const [],
};

Iterable<String> _forbiddenKeys(Object? value) sync* {
  switch (value) {
    case List():
      for (final item in value) {
        yield* _forbiddenKeys(item);
      }
    case Map():
      for (final MapEntry(:key, value: child) in value.entries) {
        if (PrivacyPatterns.extraKeyViolation('$key') != null) yield '$key';
        yield* _forbiddenKeys(child);
      }
  }
}
