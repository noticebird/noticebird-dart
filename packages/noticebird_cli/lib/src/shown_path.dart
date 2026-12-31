import 'dart:io';

/// How [path] is shown: relative to [directory], the app's folder, and
/// outside it by its last part alone. An absolute path often holds a
/// person's name, and what is printed ends up in a pipeline's log.
String shownPath(String path, Directory directory) {
  final absolute = _slashed(File(path).absolute.path);
  final root = _slashed(directory.absolute.path);
  final below = root.endsWith('/') ? root : '$root/';
  return absolute.startsWith(below)
      ? absolute.substring(below.length)
      : lastPart(absolute);
}

/// The last part of [path], whichever separator it uses.
String lastPart(String path) =>
    path.split(RegExp(r'[/\\]')).lastWhere((part) => part.isNotEmpty);

String _slashed(String path) =>
    Platform.isWindows ? path.replaceAll(r'\', '/') : path;
