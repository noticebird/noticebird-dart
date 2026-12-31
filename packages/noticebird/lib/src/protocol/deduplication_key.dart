import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:noticebird_protocol/noticebird_protocol.dart';

/// The app frames an error is known by: the first of its trace whose
/// function's name holds no space.
///
/// A closure (`Cubit.load.<anonymous closure>`) and a constructor
/// (`new Session`) do not count. An event before 0.11.0 did not carry them,
/// and an error keeps the issue it had then.
const groupedFrames = 8;

/// What [event] is deduplicated by within the client's window: the
/// exception type plus its first [groupedFrames] app frames, line numbers
/// aside, or the grouping key.
String deduplicationKey(CrashEvent event) {
  final source = switch (event.groupingKey) {
    final groupingKey? => {'groupingKey': groupingKey},
    null => {
      'exceptionType': event.exception.type,
      'frames': event.exception.stackTrace
          .split('\n')
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty && line.contains('package:'))
          .where((line) => !_spacedFunction.hasMatch(line))
          .take(groupedFrames)
          .map(_normalizedFrame)
          .toList(growable: false),
    },
  };
  return sha256.convert(utf8.encode(canonicalJsonEncode(source))).toString();
}

/// A frame whose function's name holds a space: after `#<n> ` a word is
/// followed by another word, not by the `(` of the location.
final _spacedFunction = RegExp(r'^#[0-9]+\s+[^\s(]+\s+[^\s(]');

/// [frame] without its line and column and without its frame number.
String _normalizedFrame(String frame) => frame
    .replaceAll(RegExp(r':\d+(?::\d+)?\)?$'), ')')
    .replaceAll(RegExp(r'#[0-9]+\s+'), '');
