import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'debug_file_api.dart';
import 'failure.dart';
import 'web.dart';

/// The upload can no longer be finished with this ticket: it has expired,
/// or the store has dropped what was sent. Declaring the file again gives a
/// new one.
final class TicketSpent implements Exception {
  const TicketSpent();
}

/// Uploads one archive with the resumable-upload protocol tus 1.0.0. After a
/// broken connection it asks the store how far it got and goes on there.
final class ResumableUpload {
  ResumableUpload({
    required HttpClient http,
    required Deadline deadline,
    required Pace pace,
  }) : _http = http,
       _deadline = deadline,
       _pace = pace;

  final HttpClient _http;
  final Deadline _deadline;
  final Pace _pace;

  /// How long one chunk may take: 6 MiB at 200 kbit a second.
  static const _chunkTimeout = Duration(minutes: 5);

  /// Throws [TicketSpent] when the file has to be declared again, and a
  /// [CliFailure] when that would not help.
  Future<void> send(File archive, UploadTicket ticket) async {
    if (!isPrivateRoute(ticket.url)) throw _elsewhere;
    final length = await archive.length();
    // In a row, without a byte more in the store.
    var failures = 0;

    /// [step], or null after a failure that may pass, once it is time to try
    /// again.
    Future<T?> attempt<T extends Object>(Future<T> Function() step) async {
      try {
        return await step();
      } on Object catch (error) {
        if (error is! _Unavailable && !isConnectionFailure(error)) rethrow;
      }
      if (++failures == maxFailuresInARow) {
        throw const CliFailure('its upload kept breaking off.');
      }
      await _deadline.wait(_pace.retry * (1 << failures - 1));
      return null;
    }

    Uri? location;
    while (location == null) {
      location = await attempt(() => _create(ticket, length));
    }
    final upload = location;
    var stored = 0;
    int? offset = 0;
    while (offset != length) {
      if (offset != null && offset > stored) {
        stored = offset;
        failures = 0;
      }
      // Null after a chunk that failed: only the store knows how much of it
      // arrived.
      offset = offset == null
          ? await attempt(() => _offsetOf(upload, ticket, length))
          : await attempt(
              () => _sendChunk(archive, upload, ticket, offset!, length),
            );
    }
  }

  Future<Uri> _create(UploadTicket ticket, int length) async {
    final answer = await _request('POST', ticket.url, ticket, {
      'Upload-Length': '$length',
      'Upload-Metadata': [
        for (final MapEntry(:key, :value) in ticket.metadata.entries)
          '$key ${base64.encode(utf8.encode(value))}',
      ].join(','),
    });
    final location = answer.location;
    if (answer.status != HttpStatus.created || location == null) {
      throw _refused(answer.status);
    }
    final upload = ticket.url.resolve(location);
    // The headers that let their holder upload go to no other server.
    if (!upload.isScheme(ticket.url.scheme) ||
        upload.host != ticket.url.host ||
        upload.port != ticket.url.port) {
      throw _elsewhere;
    }
    return upload;
  }

  Future<int> _offsetOf(Uri upload, UploadTicket ticket, int length) async {
    final answer = await _request('HEAD', upload, ticket, const {});
    final offset = answer.offset;
    if (answer.status >= 300 || offset == null || offset > length) {
      throw _refused(answer.status);
    }
    return offset;
  }

  Future<int> _sendChunk(
    File archive,
    Uri upload,
    UploadTicket ticket,
    int offset,
    int length,
  ) async {
    final end = min(offset + ticket.chunkBytes, length);
    final answer = await _request(
      'PATCH',
      upload,
      ticket,
      {
        'Upload-Offset': '$offset',
        HttpHeaders.contentTypeHeader: 'application/offset+octet-stream',
      },
      body: archive.openRead(offset, end),
      bodyBytes: end - offset,
    );
    // The store is elsewhere than this chunk starts: ask it where.
    if (answer.status == HttpStatus.conflict) throw const _Unavailable();
    if (answer.status >= 300) throw _refused(answer.status);
    final reached = answer.offset;
    if (reached == null || reached <= offset || reached > end) {
      throw const _Unavailable();
    }
    return reached;
  }

  Future<({int status, String? location, int? offset})> _request(
    String method,
    Uri uri,
    UploadTicket ticket,
    Map<String, String> headers, {
    Stream<List<int>>? body,
    int bodyBytes = 0,
  }) =>
      _deadline.within(body == null ? requestTimeout : _chunkTimeout, () async {
        final request = await _http.openUrl(method, uri);
        request
          ..followRedirects = false
          ..contentLength = bodyBytes;
        ticket.headers.forEach(request.headers.set);
        headers.forEach(request.headers.set);
        request.headers.set('Tus-Resumable', '1.0.0');
        if (body != null) await request.addStream(body);
        final response = await request.close();
        await response.drain<void>();
        final offset = response.headers.value('Upload-Offset');
        return (
          status: response.statusCode,
          location: response.headers.value(HttpHeaders.locationHeader),
          offset: offset == null ? null : int.tryParse(offset),
        );
      });

  static Exception _refused(int status) => switch (status) {
    429 || 423 || >= 500 => const _Unavailable(),
    // The ticket has expired, the object is there already, or the store no
    // longer knows the upload.
    400 || 401 || 403 || 404 || 409 || 410 => const TicketSpent(),
    413 => const CliFailure('it is larger than the file store takes.'),
    _ => CliFailure('the file store refused its upload ($status).'),
  };

  static const _elsewhere = CliFailure(
    'its upload was sent to an address this command does not trust.',
  );
}

/// A failure that may pass.
final class _Unavailable implements Exception {
  const _Unavailable();
}
