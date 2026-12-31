import 'dart:async';
import 'dart:io';

import 'failure.dart';

/// Whether [uri] keeps what is sent to it from others: over TLS, or to this
/// very machine.
bool isPrivateRoute(Uri uri) =>
    uri.host.isNotEmpty &&
    (uri.isScheme('https') ||
        uri.isScheme('http') &&
            const {'localhost', '127.0.0.1', '::1'}.contains(uri.host));

/// Whether [error] is a failure of the connection rather than an answer:
/// the same request may succeed the next time.
bool isConnectionFailure(Object error) =>
    error is SocketException ||
    error is HttpException ||
    error is TlsException ||
    error is TimeoutException;

/// The end of the time the whole command may take.
final class Deadline {
  Deadline(this.limit) : _elapsed = (Stopwatch()..start());

  final Duration limit;
  final Stopwatch _elapsed;

  /// [action], which fails with a [TimeoutException] when it takes longer
  /// than [limit], and with a [CliFailure] at the deadline.
  Future<T> within<T>(Duration limit, Future<T> Function() action) async {
    final left = _left;
    if (left <= Duration.zero) throw _passed;
    if (limit < left) return action().timeout(limit);
    return action().timeout(left, onTimeout: () => throw _passed);
  }

  /// Waits [duration], unless the deadline comes first: then it fails at
  /// once with a [CliFailure].
  Future<void> wait(Duration duration) {
    if (duration >= _left) throw _passed;
    return Future<void>.delayed(duration);
  }

  Duration get _left => limit - _elapsed.elapsed;

  CliFailure get _passed => CliFailure(
    'the time this command may take '
    '(${limit.inMinutes > 0 ? '${limit.inMinutes} min' : '${limit.inSeconds} s'}) '
    'is over. Run it again to go on from here, or give it longer with '
    '--timeout.',
  );
}
