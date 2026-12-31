import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

/// A debug file as the server holds it.
final class FakeDebugFile {
  FakeDebugFile(this.id, this.declaration);

  final String id;
  final Map<String, Object?> declaration;
  final List<Map<String, Object?>> builds = [];
  String status = 'pending';
  String? rejection;
  Uint8List? object;

  String get identity => identityOf(declaration);

  static String identityOf(Map<String, Object?> declaration) => [
    declaration['kind'],
    declaration['debugId'] ?? declaration['sha256'],
    if (declaration['arch'] case final arch?) arch,
  ].join(' ');
}

/// The debug-file routes and the file store behind them, by their contract:
/// a declaration with its exact fields, a resumable upload in chunks of one
/// size, a check of what arrived, and the states between.
final class FakeNoticebird {
  FakeNoticebird._(this._server);

  static const key = 'noticebird_sk_of-a-test';
  static const _signature = 'signed.upload.token';

  static Future<FakeNoticebird> start() async {
    final fake = FakeNoticebird._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    addTearDown(() => fake._server.close(force: true));
    fake._server.listen((request) => unawaited(fake._serve(request)));
    return fake;
  }

  final HttpServer _server;
  final List<FakeDebugFile> files = [];
  final Map<String, ({FakeDebugFile file, int length, BytesBuilder bytes})>
  _uploads = {};

  /// Every request, as `METHOD route`.
  final List<String> requests = [];

  /// The start offset of every chunk that came in, by debug id.
  final Map<String, List<int>> chunkOffsets = {};

  /// The most files that were pending or being checked at once.
  int mostUnfinished = 0;

  int chunkBytes = 512;

  /// The debug ids of the files the store finds too large.
  final Set<String> tooLarge = {};

  /// Answers given instead of the next ones on the API's routes.
  final List<({int status, Map<String, String> headers, String error})>
  answers = [];

  /// The offsets, by debug id, at which the connection breaks after half of
  /// the chunk arrived: each once, unless it [alwaysBreaks].
  final Map<String, Set<int>> breaksAt = {};
  bool alwaysBreaks = false;

  /// Whether the store keeps what arrived of a broken chunk, as the
  /// protocol allows.
  bool keepsPartOfChunk = false;

  /// Rejections by debug id, one for each time the file is checked.
  final Map<String, List<String>> rejections = {};

  /// How often a file is still being checked when it is looked at.
  int looksUntilChecked = 1;

  /// Whether a file is dropped when it is handed over.
  bool losesNextFile = false;

  /// Where the store says an upload is, instead of at itself.
  Uri? uploadLocation;

  Uri get url => Uri.parse('http://127.0.0.1:${_server.port}');

  FakeDebugFile fileOf(String debugId) =>
      files.singleWhere((file) => file.declaration['debugId'] == debugId);

  Future<void> _serve(HttpRequest request) async {
    final path = request.uri.path;
    requests.add('${request.method} ${path.replaceAll(RegExp(r'\d+'), '#')}');
    try {
      if (path.startsWith('/store')) {
        await _store(request);
      } else {
        await _api(request);
      }
    } on SocketException {
      // The client went away.
    }
  }

  // The API ------------------------------------------------------------------

  Future<void> _api(HttpRequest request) async {
    final body = await utf8.decodeStream(request);
    if (request.headers.value('authorization') != 'Bearer $key') {
      return _answer(request, 401, {'error': 'invalid_key'});
    }
    if (answers.isNotEmpty) {
      final (:status, :headers, :error) = answers.removeAt(0);
      headers.forEach(request.response.headers.set);
      return _answer(request, status, {'error': error});
    }
    final parts = request.uri.pathSegments;
    if (request.method == 'POST' && parts.length == 2) {
      return _declare(request, jsonDecode(body) as Map<String, Object?>);
    }
    final file = files.where((file) => file.id == parts[2]).firstOrNull;
    if (file == null) return _answer(request, 404, const {});
    if (request.method == 'POST' && parts.last == 'complete') {
      if (losesNextFile) {
        losesNextFile = false;
        files.remove(file);
        return _answer(request, 404, const {});
      }
      final handedOver = file.status == 'pending';
      if (handedOver) file.status = 'verifying';
      _looks[file.id] = looksUntilChecked;
      return _answer(request, handedOver ? 202 : 200, _stateOf(file));
    }
    if (file.status == 'verifying') {
      final left = _looks[file.id] ?? 0;
      if (left == 0) {
        _check(file);
      } else {
        _looks[file.id] = left - 1;
      }
    }
    return _answer(request, 200, _stateOf(file));
  }

  final Map<String, int> _looks = {};
  int _ids = 0;

  Future<void> _declare(
    HttpRequest request,
    Map<String, Object?> declaration,
  ) async {
    final isMapping = declaration['kind'] == 'proguard_mapping';
    final fields = {
      'kind',
      if (!isMapping) ...{'debugId', 'arch'},
      'sha256',
      'sizeBytes',
      'app',
    };
    if (!fields.containsAll(declaration.keys) ||
        !declaration.keys.toSet().containsAll(fields)) {
      return _answer(request, 400, {
        'error': 'invalid_declaration',
        'violation': 'unknownField',
        'path': r'$',
      });
    }
    final identity = FakeDebugFile.identityOf(declaration);
    var file = files.where((file) => file.identity == identity).firstOrNull;
    if (file != null &&
        (file.status == 'rejected' ||
            file.status == 'pending' &&
                file.declaration['sha256'] != declaration['sha256'])) {
      files.remove(file);
      file = null;
    }
    final created = file == null;
    if (file == null) files.add(file = FakeDebugFile('${_ids++}', declaration));
    file.builds.add(declaration['app']! as Map<String, Object?>);
    final unfinished = files
        .where((file) => const {'pending', 'verifying'}.contains(file.status))
        .length;
    if (unfinished > mostUnfinished) mostUnfinished = unfinished;
    return _answer(request, created ? 201 : 200, {
      ..._stateOf(file),
      if (file.status == 'pending' && file.object == null)
        'upload': {
          'url': '$url/store/sign',
          'headers': {'x-signature': _signature},
          'metadata': {
            'bucketName': 'debug-files',
            'objectName': file.id,
            'contentType': 'application/zip',
          },
          'chunkSizeBytes': chunkBytes,
          'expiresAt': '2100-01-01T00:00:00.000Z',
        },
    });
  }

  void _check(FakeDebugFile file) {
    final object = file.object;
    final planned = rejections[file.declaration['debugId']];
    file.rejection = switch (object) {
      _ when planned != null && planned.isNotEmpty => planned.removeLast(),
      null => 'object_missing',
      _ when object.length != file.declaration['sizeBytes'] => 'size_mismatch',
      _ when '${sha256.convert(object)}' != file.declaration['sha256'] =>
        'checksum_mismatch',
      _ => null,
    };
    file.status = file.rejection == null ? 'ready' : 'rejected';
  }

  static Map<String, Object?> _stateOf(FakeDebugFile file) => {
    'id': file.id,
    'status': file.status,
    if (file.rejection != null) 'rejection': file.rejection,
  };

  static Future<void> _answer(
    HttpRequest request,
    int status,
    Map<String, Object?> body,
  ) {
    request.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    return request.response.close();
  }

  // The file store (tus 1.0.0) -----------------------------------------------

  Future<void> _store(HttpRequest request) async {
    final headers = request.headers;
    final response = request.response;
    Future<void> end(int status) {
      response.statusCode = status;
      return response.close();
    }

    if (headers.value('x-signature') != _signature) return end(400);
    if (headers.value('tus-resumable') != '1.0.0') return end(412);
    if (headers.value('authorization') != null) return end(400);
    if (request.method == 'POST') {
      final metadata = {
        for (final pair in headers.value('upload-metadata')!.split(','))
          pair.split(' ').first: utf8.decode(
            base64.decode(pair.split(' ').last),
          ),
      };
      if (metadata['bucketName'] != 'debug-files' ||
          metadata['contentType'] != 'application/zip') {
        return end(400);
      }
      final file = files.singleWhere(
        (file) => file.id == metadata['objectName'],
      );
      if (tooLarge.contains(file.declaration['debugId'])) return end(413);
      final id = '${_uploads.length}';
      _uploads[id] = (
        file: file,
        length: int.parse(headers.value('upload-length')!),
        bytes: BytesBuilder(),
      );
      response.headers.set(
        'location',
        '${uploadLocation ?? '$url/store/sign/$id'}',
      );
      return end(201);
    }
    final upload = _uploads[request.uri.pathSegments.last];
    if (upload == null) return end(404);
    final (:file, :length, :bytes) = upload;
    if (request.method == 'HEAD') {
      response.headers
        ..set('upload-offset', '${bytes.length}')
        ..set('upload-length', '$length');
      return end(200);
    }
    final offset = int.parse(headers.value('upload-offset')!);
    if (headers.value('content-type') != 'application/offset+octet-stream') {
      return end(415);
    }
    if (offset != bytes.length) return end(409);
    final expected = length - offset < chunkBytes
        ? length - offset
        : chunkBytes;
    if (request.contentLength != expected) return end(400);
    final id = '${file.declaration['debugId']}';
    (chunkOffsets[id] ??= []).add(offset);
    final breaks = (breaksAt[id]?.remove(offset) ?? false) || alwaysBreaks;
    final chunk = await request.fold(
      BytesBuilder(),
      (builder, part) => builder..add(part),
    );
    if (breaks) {
      if (keepsPartOfChunk) {
        bytes.add(chunk.takeBytes().sublist(0, expected ~/ 2));
      }
      (await response.detachSocket(writeHeaders: false)).destroy();
      return;
    }
    bytes.add(chunk.takeBytes());
    if (bytes.length == length) file.object = bytes.toBytes();
    response.headers.set('upload-offset', '${bytes.length}');
    return end(204);
  }
}
