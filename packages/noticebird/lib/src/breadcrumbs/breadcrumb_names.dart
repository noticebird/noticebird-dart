import '../protocol/text_sanitizer.dart';

/// The names a breadcrumb gives a type, for an observer of an app's state
/// (a provider's, a notifier's; `noticebird_bloc` has the one for blocs):
/// never an object's text, only its type's name.
abstract final class BreadcrumbNames {
  /// [runtimeTypeName], a runtime type's name (`'${value.runtimeType}'`),
  /// as a breadcrumb writes it: without type arguments, a freezed
  /// `_$…Impl` reduced to its middle (`_$ReauthenticateImpl` →
  /// `Reauthenticate`), every character outside `[A-Za-z0-9_]` (a minified
  /// web name's `:`) a `_`, and without leading underscores. A name that
  /// ends in a credential word gets a `_` after it (`RefreshToken` →
  /// `RefreshToken_`) and a run of ten or more digits is cut to nine, so
  /// that the client's redaction does not take the word after the name for a
  /// credential, or the name for a phone number. Empty when nothing is left.
  ///
  /// ```dart
  /// final name = BreadcrumbNames.typeName('${notifier.runtimeType}');
  /// Noticebird.addBreadcrumb(
  ///   '$name changed',
  ///   action: 'state.$name',
  ///   category: 'state',
  ///   details: {'state': notifier.status.name},
  /// );
  /// ```
  static String typeName(String runtimeTypeName) {
    var name = runtimeTypeName;
    final generic = name.indexOf('<');
    if (generic >= 0) name = name.substring(0, generic);
    if (_freezed.firstMatch(name) case final match?) name = match[1]!;
    name = name.replaceAll(_outside, '_').replaceFirst(_leadingUnderscores, '');
    return name.isEmpty ? name : respellSymbol(name);
  }

  static final _freezed = RegExp(r'^_\$(.+)Impl$');
  static final _leadingUnderscores = RegExp('^_+');
  static final _outside = RegExp('[^A-Za-z0-9_]');
}
