import 'package:noticebird_protocol/noticebird_protocol.dart';

import 'host_mistakes.dart';

/// [given], the packages a host names as its app's own code, as an event
/// carries them ([CrashException.appPackages]): sorted, or `null` when it
/// names none.
///
/// A name that is no package's ([CrashException.appPackagePattern], so
/// `package:app/`), one a redaction pattern matches ([PrivacyPatterns]) and
/// one past [CrashException.maxAppPackages] is the host's mistake: it throws
/// an [ArgumentError] while someone looks ([hostMistakesThrow]) and is left
/// out otherwise.
List<String>? declaredAppPackages(Set<String>? given) {
  if (given == null) return null;
  final names = <String>[];
  for (final name in given) {
    final mistake = !CrashException.appPackagePattern.hasMatch(name)
        ? 'Use the name of a package as in its pubspec.yaml, such as my_app'
        : _isPersonal(name)
        ? 'Reads as a phone number, an address or a credential'
        : names.length == CrashException.maxAppPackages
        ? 'At most ${CrashException.maxAppPackages} packages'
        : null;
    if (mistake == null) {
      names.add(name);
    } else if (hostMistakesThrow) {
      throw ArgumentError.value(name, 'appPackages', mistake);
    }
  }
  return names.isEmpty ? null : List.unmodifiable(names..sort());
}

/// Whether [name] holds a match of the protocol's patterns, or would take the
/// value after it as a credential (it ends in `bearer`).
bool _isPersonal(String name) =>
    _patterns.any((pattern) => pattern.hasMatch('$name\n_'));

final _patterns = [
  for (final source in PrivacyPatterns.all)
    RegExp(source, caseSensitive: false),
];
