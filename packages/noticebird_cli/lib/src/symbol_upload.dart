import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'binary_image.dart';
import 'debug_file_api.dart';
import 'failure.dart';
import 'resumable_upload.dart';
import 'shipped_build.dart';
import 'stored_file.dart';
import 'web.dart';
import 'zip_archive.dart';

/// One symbol file of a build, ready to be uploaded: the symbols of the
/// image [key] names, or an R8 mapping when it is null.
final class SymbolUpload {
  const SymbolUpload({
    required this.label,
    required this.name,
    required this.key,
    required this.file,
    required this.builds,
  });

  /// How it is named in the output.
  final String label;

  /// The file's name in its archive.
  final String name;
  final ImageKey? key;
  final File file;

  /// The builds it is of: those of an app split by architecture each have a
  /// number of their own.
  final Set<AppBuild> builds;

  Map<String, Object?> _declaration(PackedFile packed, AppBuild build) => {
    ...switch (key) {
      null => {'kind': 'proguard_mapping'},
      final key => {
        'kind': switch (key.format) {
          BinaryFormat.machO => 'dsym',
          BinaryFormat.elf => 'elf_symbols',
        },
        'debugId': key.debugId,
        'arch': key.arch.wireName,
      },
    },
    'sha256': packed.sha256,
    'sizeBytes': packed.bytes,
    'app': {'version': build.version, 'build': build.build},
  };
}

/// Brings the symbol files of a build to the server and waits until each has
/// been checked there.
final class SymbolUploader {
  SymbolUploader({
    required DebugFileApi api,
    required ResumableUpload upload,
    required Deadline deadline,
    required Pace pace,
    required Scratch scratch,
  }) : _api = api,
       _upload = upload,
       _deadline = deadline,
       _pace = pace,
       _scratch = scratch;

  final DebugFileApi _api;
  final ResumableUpload _upload;
  final Deadline _deadline;
  final Pace _pace;
  final Scratch _scratch;

  /// How many files are packed and uploaded at once.
  static const _maxUploads = 3;

  /// How many files are on their way at once, those being checked among
  /// them: well under the 50 a project may have, which another pipeline may
  /// be using too.
  static const _maxUnderWay = 16;

  /// The largest archive the server takes.
  static const _maxArchiveBytes = 512 * 1024 * 1024;

  /// How many times a file is declared before it is given up.
  static const _maxDeclarations = 3;

  late final _slots = _Slots(_maxUploads);

  /// Uploads [files] and calls [settled] for each: with null failure once
  /// the server can use it, [uploaded] telling whether it had to be sent.
  /// Throws a [CliFailure] when the key is refused, which holds for all.
  Future<void> run(
    List<SymbolUpload> files, {
    required void Function(
      SymbolUpload file, {
      required bool uploaded,
      required CliFailure? failure,
    })
    settled,
  }) async {
    final waiting = Queue.of(files);
    var refused = false;
    Future<void> work() async {
      while (waiting.isNotEmpty && !refused) {
        final file = waiting.removeFirst();
        try {
          settled(file, uploaded: await _bring(file), failure: null);
        } on KeyRefused {
          refused = true;
        } on CliFailure catch (failure) {
          settled(file, uploaded: false, failure: failure);
        }
      }
    }

    await Future.wait([for (var i = 0; i < _maxUnderWay; i++) work()]);
    if (refused) {
      throw const CliFailure(
        'Noticebird does not know this upload key: it is revoked, of another '
        'API, or not an upload key. Make one in the project\'s settings.',
      );
    }
  }

  /// Whether [file] had to be uploaded for any of its builds.
  Future<bool> _bring(SymbolUpload file) async {
    final target = _scratch.newFile();
    try {
      final packed = await _slots.hold(
        () => packFile(file.file, target, name: file.name),
      );
      if (packed.bytes > _maxArchiveBytes) {
        throw const CliFailure('it is larger than Noticebird takes (512 MiB).');
      }
      var uploaded = false;
      for (final build in file.builds) {
        uploaded |= await _settle(packed, file._declaration(packed, build));
      }
      return uploaded;
    } finally {
      if (target.existsSync()) await target.delete();
    }
  }

  /// Whether the file had to be uploaded.
  Future<bool> _settle(
    PackedFile packed,
    Map<String, Object?> declaration,
  ) async {
    var uploaded = false;
    CliFailure? last;
    for (var turn = 0; turn < _maxDeclarations; turn++) {
      DebugFileState? file;
      try {
        file = await _slots.hold(() async {
          final (:file, :ticket) = await _api.declare(declaration);
          if (file.status != DebugFileStatus.pending) return file;
          if (ticket != null) await _upload.send(packed.file, ticket);
          uploaded = true;
          return _api.complete(file.id);
        });
      } on TicketSpent {
        last = const CliFailure('the file store did not take its upload.');
        continue;
      }
      file = await _checked(file);
      switch (file) {
        case null:
          last = const CliFailure('Noticebird lost it while it was checked.');
        case (id: _, status: DebugFileStatus.ready, rejection: _):
          return uploaded;
        case (id: _, status: _, :final rejection):
          last = CliFailure(_inWords(rejection));
          if (!_mayPass.contains(rejection)) throw last;
      }
    }
    throw last!;
  }

  /// [file] once the server has checked it: ready or rejected, or null when
  /// it is gone.
  Future<DebugFileState?> _checked(DebugFileState? file) async {
    var wait = _pace.poll;
    while (file != null &&
        file.status != DebugFileStatus.ready &&
        file.status != DebugFileStatus.rejected) {
      await _deadline.wait(wait);
      if (wait < _pace.poll * 5) wait = wait * 3 ~/ 2;
      file = await _api.find(file.id);
    }
    return file;
  }

  /// What went wrong on the way, not with the file.
  static const _mayPass = {
    'object_missing',
    'size_mismatch',
    'checksum_mismatch',
    'verification_failed',
  };

  static String _inWords(String? rejection) => switch (rejection) {
    'object_missing' => 'Noticebird found no upload of it.',
    'size_mismatch' ||
    'checksum_mismatch' => 'it did not arrive the way it was sent.',
    'verification_failed' => 'Noticebird could not finish checking it.',
    'quota_exceeded' =>
      'the project has no room for it: its symbol files take 2 GiB already, '
          'all of builds still in use.',
    'archive_too_large' => 'it is larger than Noticebird takes (2 GiB).',
    'wrong_format' ||
    'invalid_archive' => 'Noticebird cannot read it as a symbol file.',
    'debug_id_mismatch' => 'Noticebird reads another debug id from it.',
    _ => 'Noticebird rejected it (${rejection ?? 'no reason given'}).',
  };
}

/// Lets a number of actions run at once; the others wait their turn.
final class _Slots {
  _Slots(this._free);

  int _free;
  final Queue<Completer<void>> _waiting = Queue();

  Future<T> hold<T>(Future<T> Function() action) async {
    if (_free > 0) {
      _free--;
    } else {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    try {
      return await action();
    } finally {
      if (_waiting.isEmpty) {
        _free++;
      } else {
        _waiting.removeFirst().complete();
      }
    }
  }
}
