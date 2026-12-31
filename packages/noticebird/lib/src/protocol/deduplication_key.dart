import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:noticebird_protocol/noticebird_protocol.dart';

/// How many of the frames of its trace an error is known by: the first that
/// count ([isGroupedFrame]).
const groupedFrames = 8;

/// Whether an error is known by [frame], a line of its trace as an event
/// carries it: the frame of a package, with a line number, of a function
/// whose name holds no space.
///
/// So a closure (`Cubit.load.<anonymous closure>`), a constructor
/// (`new Session`) and a frame without a line (`(package:app/a.dart)`) do not
/// count. An event before 0.11.0 did not carry them, and an error keeps the
/// issue it had then.
bool isGroupedFrame(String frame) =>
    frame.contains('package:') && !_ungrouped.hasMatch(frame);

/// A function's name with a space, where after `#<n> ` a word is followed by
/// another word and not by the `(` of the location; or a location that ends
/// without a line.
final _ungrouped = RegExp(
  r'^#[0-9]+\s+[^\s(]+\s+[^\s(]|\(package:[^\s():]+\)$',
);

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
          .where(isGroupedFrame)
          .take(groupedFrames)
          .map(_normalizedFrame)
          .toList(growable: false),
    },
  };
  return sha256.convert(utf8.encode(canonicalJsonEncode(source))).toString();
}

/// [frame] without its line and column and without its frame number.
String _normalizedFrame(String frame) => frame
    .replaceAll(RegExp(r':\d+(?::\d+)?\)?$'), ')')
    .replaceAll(RegExp(r'#[0-9]+\s+'), '');
