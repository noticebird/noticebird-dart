import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'failure.dart';
import 'web.dart';

/// How long the command waits before it asks again.
final class Pace {
  const Pace({
    this.retry = const Duration(seconds: 2),
    this.poll = const Duration(seconds: 2),
  });

  /// After a failure; twice as long after each that follows.
  final Duration retry;

  /// Between two looks at a file that is being checked; half as long again
  /// each time, up to five times this.
  final Duration poll;
}

/// How many times in a row a request may fail before the command gives up:
/// after a minute, in which a server can start again.
const maxFailuresInARow = 6;

/// How long a request without a file may take.
const requestTimeout = Duration(seconds: 30);

/// The most of an answer that is read.
const _maxAnswerBytes = 64 * 1024;

/// Where a debug file stands on the server.
enum DebugFileStatus { pending, verifying, ready, rejected }

typedef DebugFileState = ({
  String id,
  DebugFileStatus status,
  String? rejection,
});

/// Where and how one archive is uploaded.
typedef UploadTicket = ({
  Uri url,
  Map<String, String> headers,
  Map<String, String> metadata,
  int chunkBytes,
});

/// The key is no upload key of a project: no request with it succeeds.
final class KeyRefused implements Exception {
  const KeyRefused();
}

/// The three debug-file routes. A refusal that passes (a rate limit, a
/// server that is not there) is waited out here, until the deadline; every
/// request may be sent twice without harm.
final class DebugFileApi {
  DebugFileApi({
    required Uri apiUrl,
    required String key,
    required HttpClient http,
    required Deadline deadline,
    required Pace pace,
  }) : _apiUrl = apiUrl,
       _key = key,
       _http = http,
       _deadline = deadline,
       _pace = pace;

  final Uri _apiUrl;
  final String _key;
  final HttpClient _http;
  final Deadline _deadline;
  final Pace _pace;

  /// Says what will be uploaded. The ticket is null when nothing is to be
  /// uploaded: the file is past that, or its object is stored already.
  Future<({DebugFileState file, UploadTicket? ticket})> declare(
    Map<String, Object?> declaration,
  ) async {
    final answer = await _request('POST', '', body: declaration);
    if (answer.status != 200 && answer.status != 201) throw _refused(answer);
    return (
      file: _state(answer.body),
      ticket: switch (answer.body['upload']) {
        null => null,
        {
          'url': final String url,
          'headers': final Map<String, Object?> headers,
          'metadata': final Map<String, Object?> metadata,
          'chunkSizeBytes': final int chunkBytes,
        }
            when chunkBytes > 0 =>
          (
            url: Uri.tryParse(url) ?? (throw _unreadable),
            headers: _texts(headers),
            metadata: _texts(metadata),
            chunkBytes: chunkBytes,
          ),
        _ => throw _unreadable,
      },
    );
  }

  /// Hands the uploaded file over to be checked; null when the server no
  /// longer has it.
  Future<DebugFileState?> complete(String id) =>
      _file('POST', '/$id/complete', const {200, 202});

  /// The file as it is; null when the server no longer has it.
  Future<DebugFileState?> find(String id) => _file('GET', '/$id', const {200});

  Future<DebugFileState?> _file(
    String method,
    String path,
    Set<int> expected,
  ) async {
    final answer = await _request(method, path);
    if (answer.status == HttpStatus.notFound) return null;
    if (!expected.contains(answer.status)) throw _refused(answer);
    return _state(answer.body);
  }

  Future<_Answer> _request(
    String method,
    String path, {
    Map<String, Object?>? body,
  }) async {
    var failures = 0;
    for (;;) {
      final Duration wait;
      try {
        final answer = await _deadline.within(
          requestTimeout,
          () => _once(method, path, body),
        );
        final unfinished = answer.error == 'too_many_unfinished';
        if (answer.status == HttpStatus.unauthorized) throw const KeyRefused();
        if (answer.status == HttpStatus.tooManyRequests || unfinished) {
          // The server is there and says to come back: no failure.
          wait = answer.retryAfter ?? _pace.poll * 5;
        } else if (answer.status >= 500) {
          if (++failures == maxFailuresInARow) throw _refused(answer);
          wait = answer.retryAfter ?? _pace.retry * (1 << failures - 1);
        } else {
          return answer;
        }
      } on Object catch (error) {
        if (!isConnectionFailure(error)) rethrow;
        if (++failures == maxFailuresInARow) {
          throw CliFailure('${_apiUrl.host} cannot be reached.');
        }
        await _deadline.wait(_pace.retry * (1 << failures - 1));
        continue;
      }
      await _deadline.wait(wait);
    }
  }

  Future<_Answer> _once(
    String method,
    String path,
    Map<String, Object?>? body,
  ) async {
    final request = await _http.openUrl(
      method,
      _apiUrl.replace(path: '${_apiUrl.path}/v1/debug-files$path'),
    );
    request
      ..followRedirects = false
      ..headers.set(HttpHeaders.authorizationHeader, 'Bearer $_key');
    if (body == null) {
      request.contentLength = 0;
    } else {
      final bytes = utf8.encode(jsonEncode(body));
      request
        ..headers.contentType = ContentType.json
        ..contentLength = bytes.length
        ..add(bytes);
    }
    final response = await request.close();
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      bytes.add(chunk);
      if (bytes.length > _maxAnswerBytes) break;
    }
    final seconds = int.tryParse(
      response.headers.value(HttpHeaders.retryAfterHeader) ?? '',
    );
    return _Answer(
      response.statusCode,
      _json(bytes.takeBytes()),
      seconds == null ? null : Duration(seconds: seconds),
    );
  }

  static Map<String, Object?> _json(Uint8List bytes) {
    try {
      return switch (jsonDecode(utf8.decode(bytes))) {
        final Map<String, Object?> json => json,
        _ => const {},
      };
    } on FormatException {
      return const {};
    }
  }

  static DebugFileState _state(Map<String, Object?> body) => switch (body) {
    {'id': final String id, 'status': final String name} => (
      id: id,
      status: DebugFileStatus.values.asNameMap()[name] ?? (throw _unreadable),
      rejection: switch (body['rejection']) {
        final String rejection => rejection,
        _ => null,
      },
    ),
    _ => throw _unreadable,
  };

  static Map<String, String> _texts(Map<String, Object?> json) => {
    for (final MapEntry(:key, :value) in json.entries) key: '$value',
  };

  static CliFailure _refused(_Answer answer) => CliFailure(switch (answer) {
    _Answer(status: 413) => 'it is larger than Noticebird takes (512 MiB).',
    _Answer(error: 'invalid_declaration', :final body) =>
      'Noticebird refused what this command says of it '
          '(${body['violation']} at ${body['path']}).',
    _Answer(:final status, :final error) =>
      'Noticebird answered $status${error == null ? '' : ' ($error)'}.',
  });

  static const _unreadable = CliFailure(
    'the answer is not one of a Noticebird API this command knows.',
  );
}

final class _Answer {
  const _Answer(this.status, this.body, this.retryAfter);

  final int status;
  final Map<String, Object?> body;
  final Duration? retryAfter;

  String? get error => switch (body['error']) {
    final String error => error,
    _ => null,
  };
}
