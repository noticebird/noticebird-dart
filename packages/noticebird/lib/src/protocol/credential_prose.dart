import 'package:noticebird_protocol/noticebird_protocol.dart';

/// A word a credential follows in running text: a
/// [PrivacyPatterns.credentialWord], or `API key` as two words, which the
/// protocol's patterns do not read as one.
final spokenCredentialWord = '(?:${PrivacyPatterns.credentialWord}|api\\s+key)';

/// A value between quotes, escaped ones included (`"a b"`, `\"a b\"`), with
/// whatever is attached to it.
const quotedValue =
    r'''(?:\\"(?:(?!\\")[^\n])*\\"|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`[^`\n]*`)\S*''';

/// [text] with the credentials it says in running text (`token abc123`,
/// `the password is hunter2`) replaced by [replacement], and the prose about
/// credentials (`the token has expired`) kept.
///
/// The word that stands where a value stands — right after a
/// [spokenCredentialWord], or after a word that leads to the value
/// ([_leadsToValue]: `is`, `value`, `Basic`) — stays only when it is one of
/// the [_plainWords], a closed list: a word it does not know may be the
/// password itself (`password hunter`), whatever it looks like. A value in
/// quotes always goes.
///
/// The rest of the clause, up to its punctuation or line break, is prose
/// until a word looks like a value: one of six or more characters with both
/// letters and digits (`password reset for abc123`), one with the padding of
/// Base64, and after `is`, `was`
/// or `equals` anything that is no plainly written word
/// (`password for bob is p@ss`). A source location, a URL and a name such as
/// `OAuth2Exception` are left alone there.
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
    final space = _space.matchAsPrefix(text, at)!;
    out.write(space[0]);
    at = space.end;
    if (at == text.length) break;
    if (watch != _Watch.value && space[0]!.contains(_lineBreak)) {
      watch = _Watch.nothing;
      continue;
    }
    final quoted = watch == _Watch.clause
        ? null
        : _quoted.matchAsPrefix(text, at);
    final word = (quoted ?? _word.matchAsPrefix(text, at)!)[0]!;
    final isValue =
        quoted != null ||
        (_isValue(word, watch) && _healthValue.matchAsPrefix(text, at) == null);
    out.write(isValue ? replacement : word);
    watch = _endsInCredentialWord.hasMatch('$previous$word')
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

/// Whether [word] is taken for a credential where [watch] says it stands.
bool _isValue(String word, _Watch watch) => switch (watch) {
  _Watch.nothing => false,
  _Watch.value => !_isPlain(word) && !_isSeparator(word),
  _Watch.statement =>
    !_plainlyWritten.hasMatch(word) &&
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
  return _states.contains(core) ? _Watch.statement : _Watch.clause;
}

/// Whether [word] is one of the [_plainWords], or some joined by a slash
/// (`missing/expired`), but for the punctuation around it.
bool _isPlain(String word) {
  if (!_wordShaped.hasMatch(word)) return false;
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
  final core = _core(word).replaceAll(_knownNames, '');
  return core.length >= 6 && _digit.hasMatch(core) && _letter.hasMatch(core);
}

final _beforeSpace = RegExp(
  '$spokenCredentialWord(?=\\s)',
  caseSensitive: false,
);
final _endsInCredentialWord = RegExp(
  '$spokenCredentialWord\$',
  caseSensitive: false,
);
final _space = RegExp(r'\s+');
final _lineBreak = RegExp(r'[\r\n]');
final _word = RegExp(r'\S+');
final _quoted = RegExp(quotedValue);
final _healthValue = RegExp(
  '\\W*${PrivacyPatterns.healthMeasure}\\s*[:=]',
  caseSensitive: false,
);

final _apostrophe = RegExp("['’]");
final _punctuationAround = RegExp(
  r'^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$',
  unicode: true,
);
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

/// What joins two parts of a text: the value may still follow it.
final _joiner = RegExp(r'^[|&+/•·]$');

/// The end of a clause: `.`, `;`, `!` or `?`, but not an ellipsis.
final _endsClause = RegExp(r'''(?:^|[^.])[.;!?]["'`”’)\]]*$''');

/// What mixes letters and digits, or signs, and is no credential: a source
/// location and a URL (the protocol's patterns read an assignment in it).
final _technical = RegExp(
  r'''^["'`(\[<]*(?:https?://\S+|[\w./:+-]+\.(?:dart|kt|java|swift|js)(?::\d+){0,2})["'`)\]>.,:;!?]*$''',
);

/// The names of protocols and encodings that hold a digit.
final _knownNames = RegExp(
  'oauth[12]|http[123]|sha-?(?:1|256|384|512)|base(?:32|64)|utf-?(?:8|16)|'
  'ipv[46]|aes-?(?:128|256)',
);

/// The words after which a value stands: `the password is hunter`,
/// `authorization header abc`, `Authorization Basic abc`.
const _leadsToValue = {
  ..._states, //
  'be', 'equal', 'now', 'currently', 'value', 'id', 'name', 'key', 'token',
  'code', 'string', 'hash', 'header', 'signature', 'scheme', 'called',
  'named', 'basic', 'digest', 'negotiate', 'ntlm',
  // Dutch.
  'zijn', 'waarde', 'nu', 'heet',
};

/// The words that state what something is, the last two in Dutch.
const _states = {'is', 'was', 'are', 'were', 'equals', 'wordt', 'werd'};

/// The words prose about a credential puts where its value could stand. A
/// closed list, with no word people take as a password (`test`, `admin`,
/// `default`, `welcome`, `secret`): what is not in it is redacted there.
const _plainWords = {
  ..._leadsToValue,
  // Function words.
  'a', 'an', 'the', 'this', 'that', 'these', 'those', 'which', 'who', 'whose',
  'when', 'while', 'where', 'because', 'if', 'then', 'than', 'so', 'as', 'at',
  'by', 'for', 'from', 'in', 'into', 'of', 'on', 'onto', 'or', 'and', 'but',
  'to', 'too', 'up', 'via', 'with', 'within', 'without', 'not', 'no', 'nor',
  'never', 'none', 'only', 'also', 'already', 'again', 'after', 'before',
  'during', 'until', 'since', 'still', 'yet', 'once', 'per', 'between',
  'under', 'over', 'out', 'off', 'both', 'either', 'neither', 'it', 'its',
  'you', 'your', 'we', 'our', 'they', 'their', 'any', 'all', 'some', 'every',
  'each', 'there', 'here', 'more', 'less', 'longer', 'please',
  // Auxiliaries, their negations without the apostrophe.
  'been', 'being', 'has', 'have', 'had', 'having', 'does', 'do', 'did', 'can',
  'cannot', 'could', 'may', 'might', 'must', 'shall', 'should', 'will',
  'would', 'need', 'needs', 'needed', 'isnt', 'wasnt', 'arent', 'werent',
  'hasnt', 'havent', 'hadnt', 'doesnt', 'dont', 'didnt', 'cant', 'couldnt',
  'mustnt', 'shouldnt', 'wont', 'wouldnt',
  // What became of it.
  'accepted', 'available', 'bad', 'blank', 'blocked', 'cached', 'cancelled',
  'closed', 'completed', 'correct', 'started', 'stopped', 'threw', 'thrown',
  'throws',
  'canceled', 'changed', 'checked', 'cleared', 'configured', 'copied',
  'corrupt', 'corrupted', 'created', 'decoded', 'decrypted', 'deleted',
  'denied', 'disabled', 'empty', 'enabled', 'encoded', 'encrypted', 'expired',
  'expires', 'expire', 'expiring', 'failed', 'failing', 'fails', 'fetched',
  'found', 'generated', 'given', 'ignored', 'inactive', 'incorrect',
  'invalid', 'invalidated', 'issued', 'loaded', 'loading', 'locked', 'lost',
  'malformed', 'matched', 'matches', 'missing', 'obtained', 'parsed',
  'passed', 'pending', 'present', 'provided', 'ready', 'received',
  'refreshed', 'refused', 'registered', 'rejected', 'removed', 'renewed',
  'replaced', 'requested', 'required', 'requires', 'reset', 'resolved',
  'retrieved', 'returned', 'returns', 'revoked', 'rotated', 'saved', 'sent',
  'set', 'signed', 'skipped', 'stale', 'stored', 'succeeded', 'successful',
  'successfully', 'unavailable', 'unauthorized', 'undefined', 'unexpected',
  'unknown', 'unregistered', 'unset', 'unsupported', 'unverified', 'updated',
  'used', 'uses', 'valid', 'validated', 'verified', 'wrong', 'null', 'nil',
  'non-null', 'true', 'false',
  // What belongs to it.
  'argument', 'attempt', 'attempts', 'audience', 'cache', 'callback', 'change',
  'changes',
  'claim',
  'claims',
  'count',
  'creation',
  'data',
  'decoding',
  'deletion',
  'endpoint',
  'error', 'errors', 'exception', 'exchange', 'expiration', 'expiry',
  'failure',
  'field',
  'flow',
  'format',
  'generation',
  'handler',
  'issuer',
  'length',
  'lifetime',
  'listener',
  'manager',
  'mismatch',
  'parameter',
  'parsing',
  'property',
  'provider',
  'refresh', 'registration', 'removal', 'renewal', 'request', 'requests',
  'response', 'result', 'retrieval', 'revocation', 'rotation', 'scope',
  'scopes',
  'service',
  'size',
  'status',
  'storage',
  'store',
  'stream',
  'sync',
  'timeout',
  'tokens',
  'type', 'update', 'validation', 'verification',
  // Dutch.
  'aan', 'al', 'als', 'beschikbaar', 'bij', 'dat', 'de', 'die', 'een', 'en',
  'fout', 'geen', 'geweigerd', 'gevonden', 'gewijzigd', 'heeft', 'het',
  'ingetrokken', 'kan', 'kon', 'leeg', 'met', 'mislukt', 'moet', 'na', 'naar',
  'niet', 'nog', 'om', 'onbekend', 'ongeldig', 'onjuist', 'ontbreekt',
  'ontvangen', 'op', 'opgehaald', 'opnieuw', 'te', 'uit', 'van', 'vereist',
  'verlopen', 'vernieuwd', 'verwijderd', 'voor', 'voordat', 'zonder',
};
