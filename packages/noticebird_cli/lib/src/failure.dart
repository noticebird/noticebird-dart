/// What stops the command or one of its files, in words for the person who
/// runs it: no key, no token and no path outside the app's folder.
final class CliFailure implements Exception {
  const CliFailure(this.message);

  final String message;

  @override
  String toString() => message;
}
