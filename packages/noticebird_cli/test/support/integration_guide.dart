import 'dart:io';

/// The file at [path], counted from the root of the repository, wherever in
/// it the test runs.
File repositoryFile(String path) {
  for (var folder = Directory.current; ; folder = folder.parent) {
    final file = File('${folder.path}/$path');
    if (file.existsSync() || folder.path == folder.parent.path) return file;
  }
}

/// The code blocks of [language] in the integration guide, in its order; only
/// those of the section with the heading [section] when that is given.
List<String> guideCode(String language, {String? section}) {
  final sections = repositoryFile(
    'docs/integration.md',
  ).readAsStringSync().split(RegExp(r'^## ', multiLine: true));
  final block = RegExp(
    '^```$language\n(.*?)^```\$',
    multiLine: true,
    dotAll: true,
  );
  return [
    for (final text in sections)
      if (section == null || text.startsWith('$section\n'))
        for (final match in block.allMatches(text)) match[1]!,
  ];
}
