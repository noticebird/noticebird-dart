/// How many of the frames of its trace an error is known by: the first that
/// count ([isGroupedFrame]).
const maxGroupedFrames = 8;

/// What a Dart error with [stackTrace], as an event carries it, is known by:
/// its first [maxGroupedFrames] frames that count, without their number, line
/// and column. The client deduplicates by them and the platform groups by them.
List<String> groupedFrames(String stackTrace) => stackTrace
    .split('\n')
    .map((line) => line.trim())
    .where(isGroupedFrame)
    .take(maxGroupedFrames)
    .map(_normalized)
    .toList(growable: false);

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

/// [frame] without its line and column and without its frame number.
String _normalized(String frame) => frame
    .replaceAll(RegExp(r':\d+(?::\d+)?\)?$'), ')')
    .replaceAll(RegExp(r'#[0-9]+\s+'), '');
