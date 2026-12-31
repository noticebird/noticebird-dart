import 'package:noticebird_protocol/noticebird_protocol.dart';

import 'credential_prose.dart';

/// Redacts from technical free text what [PrivacyPatterns] match — e-mail
/// addresses, JWTs, credentials, UUIDs, phone-number-like digit runs, IPv4
/// addresses and health values — and cuts the result to [maxLength], never
/// inside a surrogate pair ([cutText]). A surrogate that is not half of a
/// pair, which no JSON store takes, becomes U+FFFD first
/// ([replaceUnpairedSurrogates]). [replacement] is as in [redactCrashText].
///
/// The whole text is redacted before it is cut, so a cut never leaves a
/// part of a value that was redacted whole. No pattern needs a boundary
/// after its match, so a cut makes no match either; it can end the text on a
/// credential word, which is closed as [redactCrashText] closes one, within
/// [maxLength].
String sanitizeCrashText(
  String source, {
  required int maxLength,
  String replacement = _redacted,
}) {
  final redacted = _redactValues(
    replaceUnpairedSurrogates(source),
    replacement,
  );
  return _closeCredentialWord(
    cutText(redacted, maxLength),
    maxLength: maxLength,
  );
}

/// [source] with every match of the protocol's [PrivacyPatterns], and of
/// some wider patterns the client adds on top, redacted, and the prose
/// around it kept: `the token has expired` stays as it is, `token abc123`
/// becomes `token [REDACTED]` ([redactSpokenCredentials]).
///
/// The values of an event are read together on arrival, one after the
/// other, so a value that ends in a credential word would name what follows
/// it as a credential: `bearer` any value, `token` one that starts with `:`
/// or `=`. Such a text gets a full stop after the word (`deleteDeviceToken`
/// → `deleteDeviceToken.`), which no pattern reads over. One that ends in an
/// assignment without its value (`token:`) has it redacted.
///
/// Each match becomes [replacement], `[REDACTED]` by default; a value whose
/// protocol field allows fewer characters (an image name) passes one it
/// allows. No pattern may match it.
String redactCrashText(String source, {String replacement = _redacted}) =>
    _closeCredentialWord(_redactValues(source, replacement));

/// [source] with every credential, identifier and health value redacted.
/// The rules run until nothing changes, since a redaction can set off a
/// match the rules before it did not see.
String _redactValues(String source, String replacement) {
  var value = source;
  for (var round = 0; round < _maxRounds; round++) {
    var redacted = value;
    for (final pattern in _credentialPatterns) {
      redacted = redacted.replaceAll(pattern, replacement);
    }
    redacted = redactSpokenCredentials(redacted, replacement: replacement);
    for (final pattern in _valuePatterns) {
      redacted = redacted.replaceAll(pattern, replacement);
    }
    if (redacted == value) break;
    value = redacted;
  }
  return value;
}

/// [text] with a full stop after the credential word it ends in, in place of
/// the whitespace after it, or [text] when it ends in none. At [maxLength]
/// the full stop takes the place of the word's last letter, which leaves no
/// credential word.
String _closeCredentialWord(String text, {int? maxLength}) {
  final last = _credentialWordAtEnd.firstMatch(text);
  if (last == null) return text;
  final word = text.substring(0, last.start + last[1]!.length);
  return '${maxLength == null ? word : cutText(word, maxLength - 1)}.';
}

/// [route] as an event carries it — redacted like any other text and cut to
/// the protocol's [CrashEvent.maxRouteTemplateLength], which a redaction can
/// grow it past — or
/// null when it is not a template's shape, a path from the root.
///
/// The route a host sets and the one a native report's run recorded both
/// pass here, the latter because an earlier version may have stored it
/// unredacted.
String? sanitizeRouteTemplate(String route) => route.startsWith('/')
    ? sanitizeCrashText(route, maxLength: CrashEvent.maxRouteTemplateLength)
    : null;

/// [symbol] — a function, method or native frame symbol — spelled so that
/// no [PrivacyPatterns] pattern reads it as personal data or a credential,
/// keeping every word.
///
/// A run of ten digits reads as a phone number, a namespace such as
/// `auth::token::` as a credential assignment, a dotted version (`1.2.3.4`) as
/// an IPv4 address, a JWT-shaped name as a token, and a name ending in a
/// credential word names what follows it as a credential (`AuthHeader.bearer`
/// the frame's location, `Session.refreshToken` a native symbol from the root
/// namespace, `::alloc`). So a run of ten digits is cut to nine
/// ([shortenDigitRuns]), a symbol that reads as an assignment spells its
/// namespaces with dots, an address or a token its dots with underscores,
/// and a symbol ending in a credential word gets an underscore after it, cut
/// so that it stays within [NativeFrame.maxSymbolLength]. An empty symbol
/// becomes `_`. A symbol's
/// characters allow no e-mail address, UUID or whitespace; a caller whose
/// symbol may hold more checks what it sends.
String respellSymbol(String symbol) {
  var safe = shortenDigitRuns(symbol);
  if (_assignmentLike.hasMatch(safe)) safe = safe.replaceAll(':', '.');
  // After the namespaces: `token:1:2:3:4` only reads as an address once its
  // colons are dots.
  safe = safe.replaceAllMapped(
    _dottedValue,
    (match) => match[0]!.replaceAll('.', '_'),
  );
  if (_endsInCredentialWord.hasMatch(safe)) {
    safe = '${cutText(safe, NativeFrame.maxSymbolLength - 1)}_';
  }
  return safe.isEmpty ? '_' : safe;
}

/// [value] with every run of ten or more digits, which reads as a phone
/// number, cut to its first nine.
String shortenDigitRuns(String value) =>
    value.replaceAllMapped(_longDigitRun, (match) => match[0]!.substring(0, 9));

/// [value] as an event carries it: a string redacted and shortened to the
/// protocol's [maxTagValueLength], any other scalar as it is.
TagScalar sanitizeTagValue(TagScalar value) =>
    value is String ? clampTagValue(redactCrashText(value)) : value;

/// [groupingKey] as an event carries it: each part redacted and shortened
/// to the protocol's [CrashEvent.maxGroupingKeyPartLength], empty parts left
/// out, and the first [CrashEvent.maxGroupingKeyParts] kept; `null` when no
/// part is left, so the event carries no key. Shortened
/// rather than rejected, as a tag value is: a key the protocol would refuse
/// must not cost the report.
List<String>? sanitizeGroupingKey(List<String> groupingKey) {
  final parts = [
    for (final part in groupingKey)
      if (part.isNotEmpty)
        sanitizeCrashText(part, maxLength: CrashEvent.maxGroupingKeyPartLength),
  ].take(CrashEvent.maxGroupingKeyParts).toList();
  return parts.isEmpty ? null : List.unmodifiable(parts);
}

/// [dependency] as an event carries it, or `null` when a redaction pattern
/// matches its name or its code (a phone-number-like digit run, a UUID, an
/// IPv4 address, a name that ends in `bearer`): a name is a service's and
/// nothing else, so such a dependency is left out whole rather than
/// redacted, never the event.
CrashDependency? sanitizeDependency(CrashDependency dependency) =>
    _holdsMatch(dependency.name) ||
        (dependency.code != null && _holdsMatch(dependency.code!))
    ? null
    : dependency;

/// [termination] as an event carries it: without a namespace the protocol
/// refuses ([NativeTermination.namespacePattern]) or a redaction pattern
/// matches (`SIM_31612345678`). It is left out rather than redacted, since
/// its pattern has no room for `[REDACTED]`.
NativeTermination sanitizeTermination(NativeTermination termination) {
  final namespace = termination.namespace;
  return namespace == null ||
          (NativeTermination.namespacePattern.hasMatch(namespace) &&
              !_holdsMatch(namespace))
      ? termination
      : NativeTermination(state: termination.state);
}

/// [breadcrumb] as an event or a feedback report carries it, and how many
/// of its values were left out ([SanitizedBreadcrumb]); its `step` is
/// `null` when the protocol refuses it even so ([TypedBreadcrumb.check]),
/// such as a message left empty. A bad breadcrumb costs only itself, a bad
/// value only itself, never the event or the report that carries the trail.
///
/// - The message's U+0000 characters go, and its line breaks and other
///   control characters ([TypedBreadcrumb.controlPattern]) become spaces;
///   it is redacted ([redactCrashText]) and cut to
///   [TypedBreadcrumb.maxMessageLength], never inside a surrogate pair.
/// - An action or a category outside its pattern, or one a redaction
///   pattern matches (it names an id or a credential), is left out: the
///   step is kept without it.
/// - A detail entry is left out when its name is no detail name
///   ([TypedBreadcrumb.isDetailName]) or names a credential, a health measure
///   or an identity on its own ([PrivacyPatterns.extraKeyViolation]), when
///   its value is no detail value ([TypedBreadcrumb.isDetailValue]), when
///   [strict] and its value is a string, and when a redaction pattern
///   matches the entry read as one text ([TypedBreadcrumb.detailEntryText]),
///   so a number reads with its name (`contact: 31612345678`). The entries
///   past [TypedBreadcrumb.maxDetails] are left out too.
/// - A step over [TypedBreadcrumb.maxEncodedBytes] loses its last details
///   entries first, in the order they were given, and then the end of its
///   message, until it fits.
///
/// Every value left out of a kept step counts in `detailsDropped`, and so does
/// a message that was cut, once, whether to its length or to the step's
/// bytes.
SanitizedBreadcrumb sanitizeBreadcrumb(
  TypedBreadcrumb breadcrumb, {
  required bool strict,
}) {
  var dropped = 0;
  String? kept(String? value, int maxLength, RegExp pattern) {
    if (value == null) return null;
    if (value.length <= maxLength &&
        pattern.hasMatch(value) &&
        !_holdsMatch(value)) {
      return value;
    }
    dropped++;
    return null;
  }

  final action = kept(
    breadcrumb.action,
    TypedBreadcrumb.maxActionLength,
    TypedBreadcrumb.actionPattern,
  );
  final category = kept(
    breadcrumb.category,
    TypedBreadcrumb.maxCategoryLength,
    TypedBreadcrumb.categoryPattern,
  );
  final details = <String, Object>{};
  for (final MapEntry(:key, :value) in breadcrumb.details.entries) {
    if (details.length < TypedBreadcrumb.maxDetails &&
        _keepsEntry(key, value, strict: strict)) {
      details[key] = value;
    } else {
      dropped++;
    }
  }
  final oneLine = breadcrumb.message
      .replaceAll('\u0000', '')
      .replaceAll(TypedBreadcrumb.lineBreakPattern, ' ')
      .replaceAll(TypedBreadcrumb.controlPattern, ' ');
  var message = sanitizeCrashText(
    oneLine,
    maxLength: TypedBreadcrumb.maxMessageLength,
  );
  var messageCut =
      redactCrashText(replaceUnpairedSurrogates(oneLine)).length >
      TypedBreadcrumb.maxMessageLength;
  TypedBreadcrumb step() => TypedBreadcrumb(
    at: breadcrumb.at.toUtc(),
    message: message,
    action: action,
    category: category,
    level: breadcrumb.level,
    details: Map.unmodifiable(details),
  );

  var sanitized = step();
  for (
    var over = sanitized.encodedBytes - TypedBreadcrumb.maxEncodedBytes;
    over > 0 && message.isNotEmpty;
    over = sanitized.encodedBytes - TypedBreadcrumb.maxEncodedBytes
  ) {
    if (details.isNotEmpty) {
      details.remove(details.keys.last);
      dropped++;
    } else {
      // A character takes at most three bytes encoded (no control is left
      // to take six), so at least this many go.
      final cut = (over + 2) ~/ 3;
      messageCut = true;
      message = sanitizeCrashText(
        message,
        maxLength: cut < message.length ? message.length - cut : 0,
      );
    }
    sanitized = step();
  }
  try {
    sanitized.check();
    return (step: sanitized, detailsDropped: dropped + (messageCut ? 1 : 0));
  } on ProtocolException {
    return (step: null, detailsDropped: 0);
  }
}

/// A breadcrumb as [sanitizeBreadcrumb] made it: the `step` a trail
/// carries, or `null` for one the protocol refuses even so, and how many of
/// its values were left out of the step.
typedef SanitizedBreadcrumb = ({TypedBreadcrumb? step, int detailsDropped});

/// The trail [sanitized] (oldest first, each made by [sanitizeBreadcrumb])
/// as an event or a report carries it: the refused steps left out, and
/// then the oldest steps until the trail takes at most [maxBytes]
/// ([TypedBreadcrumb.trailBytes]); with what went, as [BreadcrumbDrops].
({List<TypedBreadcrumb> steps, BreadcrumbDrops drops}) sanitizeTrail(
  Iterable<SanitizedBreadcrumb> sanitized, {
  required int maxBytes,
}) {
  var stepsDropped = 0;
  final kept = <({TypedBreadcrumb step, int detailsDropped, int bytes})>[];
  for (final (:step, :detailsDropped) in sanitized) {
    if (step == null) {
      stepsDropped++;
    } else {
      kept.add((
        step: step,
        detailsDropped: detailsDropped,
        bytes: step.encodedBytes,
      ));
    }
  }
  // `[`, `]` and a comma between two steps, around the steps' own bytes.
  var bytes = kept.fold(kept.isEmpty ? 2 : kept.length + 1, (sum, item) {
    return sum + item.bytes;
  });
  var first = 0;
  while (bytes > maxBytes && first < kept.length) {
    bytes -= kept[first].bytes + (first < kept.length - 1 ? 1 : 0);
    first++;
    stepsDropped++;
  }
  final steps = kept.skip(first);
  return (
    steps: List.unmodifiable([for (final item in steps) item.step]),
    // A step left out whole counts as a step, not as its values.
    drops: BreadcrumbDrops(
      detailsDropped: steps.fold(0, (sum, item) => sum + item.detailsDropped),
      stepsDropped: stepsDropped,
    ),
  );
}

/// Whether the detail entry [name] → [value] goes out under [strict]: by the
/// rules of [sanitizeBreadcrumb].
bool _keepsEntry(String name, Object value, {required bool strict}) =>
    TypedBreadcrumb.isDetailName(name) &&
    PrivacyPatterns.extraKeyViolation(name) == null &&
    TypedBreadcrumb.isDetailValue(value) &&
    !(strict && value is String) &&
    !_holdsMatch(TypedBreadcrumb.detailEntryText(name, value));

/// Whether [text] holds a value the redaction takes out, or takes the value
/// after it as a credential (it ends in `bearer`). Another credential word
/// at its end (`auth.refreshToken`) names one and holds none.
bool _holdsMatch(String text) =>
    _redactValues(text, _redacted) != text ||
    _valuePatterns.any((pattern) => pattern.hasMatch('$text\n_'));

/// Every round that changes the text turns a match into the replacement,
/// which no pattern matches, so the fixed point comes within a few rounds; the
/// bound only caps what a pathological text costs.
const _maxRounds = 8;

const _redacted = '[REDACTED]';

/// A credential assigned to its word or known by its form, wider than the
/// protocol's patterns on purpose. They run first, so a value goes with its
/// scheme or its quotes.
final _credentialPatterns = _expressions([
  // A three-part token whose payload is not JSON (an encrypted JWT).
  r'eyJ[\w-]+\.[\w-]+\.[\w-]+',
  '$spokenCredentialWord\\s*$_assigns\\s*$_assigned',
  // An assignment to a word in quotes, as JSON writes one. A letter after
  // the colon is prose: `no value for "token": check the settings`.
  '$spokenCredentialWord$_quotes\\s*$_assigns\\s*(?=[^\\sA-Za-z>])$_assigned',
  // An assignment at the end, which would take the next value as its own.
  '$spokenCredentialWord\\s*$_assigns\\s*\$',
]);

/// The protocol's patterns, after two wider ones, so a health value goes as
/// a whole.
final _valuePatterns = _expressions([
  // A UUID-shaped hex run of any version.
  r'\b[0-9a-fA-F]{8}-[0-9a-fA-F-]{27}',
  _healthValue,
  ...PrivacyPatterns.all,
]);

/// The quotes that close a key, escaped or not.
const _quotes = r"""[\\"'`]+""";

/// What stands between a word and the value assigned to it.
const _assigns = '(?:=>|[:=]+)';

/// An assigned credential: the names of a way to authorize and the words
/// that end in a credential word before it (`Basic …`, `Bearer token …`),
/// and the value, whole when it is in quotes or a health value.
final _assigned =
    '(?:(?:basic|digest|negotiate|ntlm|\\S*$spokenCredentialWord)\\s+)*'
    '(?:$quotedValue|\\W*$_healthValue|\\S+)';

/// A health value up to the next separator.
final _healthValue =
    '\\b${PrivacyPatterns.healthMeasure}\\b\\s*[:=]\\s*\\S[^\\n,;]*';

List<RegExp> _expressions(List<String> sources) => [
  for (final source in sources) RegExp(source, caseSensitive: false),
];

final _longDigitRun = RegExp(r'\d{10,}');
final _assignmentLike = RegExp(
  '${PrivacyPatterns.credentialKey}\\s*[:=]',
  caseSensitive: false,
);
final _dottedValue = RegExp(
  '${PrivacyPatterns.ipv4}|${PrivacyPatterns.jwt}',
  caseSensitive: false,
);
final _endsInCredentialWord = RegExp(
  '${PrivacyPatterns.credentialWord}\$',
  caseSensitive: false,
);
final _credentialWordAtEnd = RegExp(
  '(${PrivacyPatterns.credentialWord})\\s*\$',
  caseSensitive: false,
);
