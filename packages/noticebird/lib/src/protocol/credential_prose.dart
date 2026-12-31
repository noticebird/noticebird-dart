import 'package:noticebird_protocol/noticebird_protocol.dart';

/// A word a credential follows in running text: a
/// [PrivacyPatterns.credentialWord], or `API key` as two words. The protocol
/// knows the spellings of a field's name (`api_key`, `apiKey`), which it
/// refuses a value after; two words are how prose says it.
final spokenCredentialWord = '(?:${PrivacyPatterns.credentialWord}|api\\s+key)';

/// The names of the ways to authorize that stand before their credential.
/// `bearer` is a [PrivacyPatterns.credentialWord].
const authorizationSchemes = {'basic', 'digest', 'negotiate', 'ntlm'};

/// One of the [authorizationSchemes], as a group.
final authorizationScheme = '(?:${authorizationSchemes.join('|')})';

/// A [spokenCredentialWord] a word ends in. What is attached to words in quotes
/// stops before one: after a quote that was never closed the next opening
/// quote reads as its end, and the word there names the value behind it
/// (`password: "x`, `"token is abc123"`).
final credentialWordAhead = '$spokenCredentialWord(?:\\s|\\.?\$)';

/// A value between quotes, escaped ones included (`"a b"`, `\"a b\"`). One
/// the text ends in counts as closed: a cut may have taken its last quote.
const quotedValue =
    r'''(?:\\"(?:(?!\\")[^\n])*(?:\\"|$)|"(?:\\.|[^"\\\n])*(?:"|\\?$)|'(?:\\.|[^'\\\n])*(?:'|\\?$)|`[^`\n]*(?:`|$))''';

/// [text] with the credentials it says in running text (`token abc123`,
/// `the password is hunter2`) replaced by [replacement], and the prose about
/// credentials (`the token has expired`) kept.
///
/// The word that stands where a value stands — right after a
/// [spokenCredentialWord], or after a word that leads to the value
/// ([_leadsToValue]: `is`, `value`, `Basic`) — stays only when it is one of
/// the [_plainWords], a closed list: a word it does not know may be the
/// password itself (`password hunter`), whatever it looks like. A value in
/// quotes always goes there.
///
/// The rest of the clause, up to its punctuation or line break, is prose
/// until a word looks like a value: one of six or more characters with both
/// letters and digits (`password reset for abc123`), one with the padding
/// of Base64, one [replacement] already took a part of, and words in quotes
/// unless each is one of the [_plainWords] or they are a call (`load()`).
/// After `is`, `was` or `equals` it is anything that is no plainly written
/// word (`password for bob is p@ss`). What is [_technical] is left alone
/// there.
///
/// The credential word itself is kept. What the protocol's patterns match
/// (`bearer …`, `token: …`) they redact, before or after this; so the start
/// of a health value (`glucose: 5.4`) stays here, for its pattern to take
/// with the whole value.
String redactSpokenCredentials(String text, {required String replacement}) {
  final out = StringBuffer();
  var watch = _Watch.nothing;
  var previous = '';
  var at = 0;
  while (at < text.length) {
    if (watch == _Watch.nothing) {
      final next = _beforeSpace.allMatches(text, at).firstOrNull;
      if (next == null) break;
      out.write(text.substring(at, next.end));
      at = next.end;
      watch = _Watch.value;
    }
    // None where a word is read in two: before a credential word attached to
    // words in quotes, and before a health value.
    final space = _space.matchAsPrefix(text, at)!;
    out.write(space[0]);
    at = space.end;
    if (at == text.length) break;
    if (watch != _Watch.value && space[0]!.contains(_lineBreak)) {
      watch = _Watch.nothing;
      continue;
    }
    final quoted = _quoted.matchAsPrefix(text, at);
    final health = _healthAssignment.matchAsPrefix(text, at);
    final word = (quoted ?? health ?? _word.matchAsPrefix(text, at)!)[0]!;
    final isValue =
        (quoted != null && _isQuotedValue(word, watch)) ||
        (health == null &&
            (_isPartOfValue(word, replacement) || _isValue(word, watch)));
    out.write(isValue ? replacement : word);
    watch = _endsInSpokenCredentialWord.hasMatch('$previous$word')
        ? _Watch.value
        : isValue
        ? _Watch.clause
        : _watchAfter(word, watch);
    // Only `API key` needs the word before it.
    previous = word.toLowerCase().endsWith('api') ? 'api ' : '';
    at += word.length;
  }
  out.write(text.substring(at));
  return out.toString();
}

/// What the next word is read as.
enum _Watch {
  /// No credential word came before it in its clause.
  nothing,

  /// It stands where a value stands: only one of the [_plainWords] stays.
  value,

  /// It follows `is`, `was` or `equals` further on in the clause: only a
  /// plainly written word stays.
  statement,

  /// It is further on in the clause: it stays unless it looks like a value.
  clause,
}

/// Whether [replacement] took a part of [word] and left another part.
bool _isPartOfValue(String word, String replacement) =>
    word.contains(replacement) &&
    !_technical.hasMatch(word) &&
    word.replaceAll(replacement, '').contains(_letterOrDigit);

/// Whether [quoted], words in quotes and what is attached to them, is taken
/// for a credential where [watch] says it stands.
bool _isQuotedValue(String quoted, _Watch watch) =>
    watch == _Watch.value ||
    !(_technical.hasMatch(quoted) ||
        _quotedCall.hasMatch(quoted) ||
        quoted
            .replaceAll(_quoteMark, '')
            .trim()
            .split(_spaces)
            .every(_isPlain));

/// Whether [word] is taken for a credential where [watch] says it stands.
bool _isValue(String word, _Watch watch) => switch (watch) {
  _Watch.nothing => false,
  _Watch.value => !_isPlain(word) && !_isSeparator(word),
  _Watch.statement =>
    !(word.length <= _maxWordLength && _plainlyWritten.hasMatch(word)) &&
        !_isSeparator(word) &&
        !_technical.hasMatch(word),
  _Watch.clause => _looksLikeValue(word) && !_technical.hasMatch(word),
};

/// What the word after [word] is read as, when [word] stays and stood where
/// [watch] says.
_Watch _watchAfter(String word, _Watch watch) {
  if (_dash.hasMatch(word)) return watch;
  if (_endsClause.hasMatch(word)) return _Watch.nothing;
  final core = _core(word);
  if (watch == _Watch.value &&
      _leadsToValue.contains(core) &&
      !word.endsWith(',')) {
    return _Watch.value;
  }
  if (word.endsWith(':') && _handedOver.contains(core)) return _Watch.value;
  return _states.contains(core) ? _Watch.statement : _Watch.clause;
}

/// Whether [word] is one of the [_plainWords], or some joined by a slash
/// (`missing/expired`), but for the punctuation around it.
bool _isPlain(String word) {
  if (word.length > _maxWordLength || !_wordShaped.hasMatch(word)) return false;
  final core = _core(word);
  return _plainWords.contains(core) ||
      core.split('/').every(_plainWords.contains);
}

/// [word] as the word lists spell it: in lower case, without the
/// punctuation around it and without apostrophes.
String _core(String word) => word
    .toLowerCase()
    .replaceAll(_apostrophe, '')
    .replaceAll(_punctuationAround, '');

bool _isSeparator(String word) =>
    _dash.hasMatch(word) || _joiner.hasMatch(word);

/// Whether [word] mixes letters and digits, or ends in the padding of Base64.
bool _looksLikeValue(String word) {
  if (_padded.hasMatch(word)) return true;
  if (!_digit.hasMatch(word)) return false;
  final core = _core(word).replaceAll(_knownNames, '');
  return core.length >= 6 && _digit.hasMatch(core) && _letter.hasMatch(core);
}

/// Longer than any word of prose with the punctuation around it.
const _maxWordLength = 64;

final _beforeSpace = RegExp(
  '$spokenCredentialWord(?=\\s)',
  caseSensitive: false,
);
final _endsInSpokenCredentialWord = RegExp(
  '$spokenCredentialWord\$',
  caseSensitive: false,
);
final _space = RegExp(r'\s*');
final _spaces = RegExp(r'\s+');
final _lineBreak = RegExp(r'[\r\n]');

/// A word, up to the health value attached to it.
final _word = RegExp('(?:(?!$_healthKey)\\S)+|\\S+', caseSensitive: false);
final _quoted = RegExp(
  '\\(*$quotedValue(?:(?!$credentialWordAhead)\\S)*',
  caseSensitive: false,
);
final _quoteMark = RegExp(r'''[\\"'`]''');
final _healthKey = '\\b${PrivacyPatterns.healthMeasure}\\s*[:=]';
final _healthAssignment = RegExp('\\W*$_healthKey\\S*', caseSensitive: false);

final _apostrophe = RegExp("['’]");
final _punctuationAround = RegExp(
  r'^[^\p{L}\p{N}]+|(?<![^\p{L}\p{N}])[^\p{L}\p{N}]+$',
  unicode: true,
);
final _letterOrDigit = RegExp(r'[\p{L}\p{N}]', unicode: true);
final _digit = RegExp(r'\d');
final _padded = RegExp(r'[A-Za-z0-9+/]{8}={1,2}[^A-Za-z0-9]*$');
final _letter = RegExp(r'\p{L}', unicode: true);

/// A word of letters with the punctuation prose puts around one, and no
/// other sign: `expired!`, `(not`, but not `expired!@#` or `not$`.
final _wordShaped = RegExp(
  r'''^[(\[{<*_“‘]*[\p{L}'’/-]+["'`”’)\]}>*_.,:;!?…]*$''',
  unicode: true,
);

/// A [_wordShaped] word in lower case, but for a first capital.
final _plainlyWritten = RegExp(
  r'''^[(\[{<*_“‘]*\p{L}[\p{Ll}'’-]*["'`”’)\]}>*_.,:;!?…]*$''',
  unicode: true,
);

/// What stands between a credential word and its value without being either.
final _dash = RegExp(r'^(?:[-–—~]{1,3}>?|→|[(\[{<]|\.{3}|…)$');

/// What joins two parts of a text. What follows it is read as the rest of
/// the clause (`refreshToken | retry: 1`), no longer as the value.
final _joiner = RegExp(r'^[|&+/•·]$');

/// The end of a clause: `.`, `;`, `!` or `?`, but not an ellipsis.
final _endsClause = RegExp(r'''(?:^|[^.])[.;!?]["'`”’)\]]*$''');

/// What mixes letters and digits, or signs, and is no credential: a source
/// location, a URL (an assignment and a login in it are redacted on their
/// own), a time of day, an error code of 32 bits (`0x80090030`) and an Apple
/// device model (`iPhone15,2`).
final _technical = RegExp(
  r'''^["'`(\[<]*(?:https?://\S+|[\w./:+-]+\.(?:dart|kt|java|swift|js)(?::\d+){0,2}|\d\d:\d\d(?::\d\d(?:\.\d{1,6})?)?Z?|0x[0-9A-Fa-f]{1,8}|(?:iPhone|iPad|iPod|Watch|AppleTV|Mac[A-Za-z]{0,10})\d{1,2},\d{1,2})["'`)\]>.,:;!?]*$''',
);

/// A call in quotes, as a text about code writes one.
final _quotedCall = RegExp(r'''^\(*["'`][\w$.]+\(\)["'`][).,:;!?]*$''');

/// The names of protocols and encodings that hold a digit.
final _knownNames = RegExp(
  r'oauth[12]|http/?[123](?:\.\d)?|sha-?(?:1|256|384|512)|base(?:32|64)|'
  r'utf-?(?:8|16)|ipv[46]|aes-?(?:128|256)',
);

/// The words after which a value stands: `the password is hunter`,
/// `authorization header abc`, `Authorization Basic abc`.
const _leadsToValue = {
  ...authorizationSchemes,
  ..._states,
  // English.
  'be', 'called', 'code', 'currently', 'equal', 'hash', 'header', 'id', 'key',
  'name', 'named', 'now', 'scheme', 'signature', 'token', 'value',
  // Dutch.
  'heet', 'nu', 'waarde', 'zijn',
};

/// The words that state what something is, the last two in Dutch.
const _states = {'is', 'was', 'are', 'were', 'equals', 'wordt', 'werd'};

/// The words that say a credential was handed over. With a colon after it one
/// leads to the value (`Incorrect API key provided: abc`).
const _handedOver = {
  // English.
  'entered', 'given', 'obtained', 'passed', 'provided', 'received', 'returned',
  'sent', 'supplied', 'used',
  // Dutch.
  'gebruikt', 'gegeven', 'ingevoerd', 'ontvangen',
};

/// The words prose about a credential puts where its value could stand:
/// grammar, what became of a credential and what belongs to one. A closed
/// list, for what is not in it is redacted there. A word known as a default
/// or common password stays out of it however plain it is (`admin`,
/// `default`, `field`, `manager`, `service`, `test`); a password that is one
/// of these words all the same reads as prose, and stays.
const _plainWords = {
  ..._leadsToValue,
  // Function words.
  'a', 'after', 'again', 'all', 'already', 'also', 'an', 'and', 'any', 'as',
  'at', 'because', 'before', 'between', 'both', 'but', 'by', 'during', 'each',
  'either', 'every', 'for', 'from', 'here', 'if', 'in', 'into', 'it', 'its',
  'less', 'longer', 'more', 'neither', 'never', 'no', 'none', 'nor', 'not',
  'of', 'off', 'on', 'once', 'only', 'onto', 'or', 'our', 'out', 'over', 'per',
  'please', 'since', 'so', 'some', 'still', 'than', 'that', 'the', 'their',
  'then', 'there', 'these', 'they', 'this', 'those', 'to', 'too', 'under',
  'until', 'up', 'via', 'we', 'when', 'where', 'which', 'while', 'who', 'whose',
  'with', 'within', 'without', 'yet', 'you', 'your',
  // Auxiliaries, their negations without the apostrophe.
  'arent', 'been', 'being', 'can', 'cannot', 'cant', 'could', 'couldnt', 'did',
  'didnt', 'do', 'does', 'doesnt', 'dont', 'had', 'hadnt', 'has', 'hasnt',
  'have', 'havent', 'having', 'isnt', 'may', 'might', 'must', 'mustnt', 'need',
  'needed', 'needs', 'shall', 'should', 'shouldnt', 'wasnt', 'werent', 'will',
  'wont', 'would', 'wouldnt',
  // What became of it.
  'accepted', 'available', 'bad', 'blank', 'blocked', 'cached', 'canceled',
  'cancelled', 'changed', 'checked', 'cleared', 'closed', 'completed',
  'configured', 'copied', 'correct', 'corrupt', 'corrupted', 'created',
  'decoded', 'decrypted', 'deleted', 'denied', 'disabled', 'empty', 'enabled',
  'encoded', 'encrypted', 'expire', 'expired', 'expires', 'expiring', 'failed',
  'failing', 'fails', 'false', 'fetched', 'found', 'generated', 'given',
  'ignored', 'inactive', 'incorrect', 'invalid', 'invalidated', 'issued',
  'loaded', 'loading', 'locked', 'lost', 'malformed', 'matched', 'matches',
  'missing', 'nil', 'non-null', 'null', 'obtained', 'parsed', 'passed',
  'pending', 'present', 'provided', 'ready', 'received', 'refreshed', 'refused',
  'registered', 'rejected', 'removed', 'renewed', 'replaced', 'requested',
  'required', 'requires', 'reset', 'resolved', 'retrieved', 'returned',
  'returns', 'revoked', 'rotated', 'saved', 'sent', 'set', 'signed', 'skipped',
  'stale', 'started', 'stopped', 'stored', 'succeeded', 'successful',
  'successfully', 'threw', 'thrown', 'throws', 'true', 'unauthorized',
  'unavailable', 'undefined', 'unexpected', 'unknown', 'unregistered', 'unset',
  'unsupported', 'unverified', 'updated', 'used', 'uses', 'valid', 'validated',
  'verified', 'wrong',
  // What belongs to it.
  'argument', 'attempt', 'attempts', 'audience', 'callback', 'claim', 'claims',
  'count', 'creation', 'decoding', 'deletion', 'endpoint', 'error', 'errors',
  'exception', 'exchange', 'expiration', 'expiry', 'failure', 'flow', 'format',
  'generation', 'issuer', 'length', 'lifetime', 'mismatch', 'parameter',
  'parsing', 'property', 'provider', 'refresh', 'registration', 'removal',
  'renewal', 'request', 'requests', 'response', 'result', 'retrieval',
  'revocation', 'rotation', 'scope', 'scopes', 'size', 'status', 'storage',
  'sync', 'timeout', 'tokens', 'type', 'update', 'validation', 'verification',
  // Dutch.
  'aan', 'al', 'als', 'beschikbaar', 'bij', 'dat', 'de', 'die', 'een', 'en',
  'fout', 'geen', 'gevonden', 'geweigerd', 'gewijzigd', 'heeft', 'het',
  'ingetrokken', 'kan', 'kon', 'leeg', 'met', 'mislukt', 'moet', 'na', 'naar',
  'niet', 'nog', 'om', 'onbekend', 'ongeldig', 'onjuist', 'ontbreekt',
  'ontvangen', 'op', 'opgehaald', 'opnieuw', 'te', 'uit', 'van', 'vereist',
  'verlopen', 'vernieuwd', 'verwijderd', 'voor', 'voordat', 'zonder',
};
