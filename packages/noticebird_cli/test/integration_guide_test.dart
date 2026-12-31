import 'package:noticebird_cli/src/cli.dart';
import 'package:test/test.dart';

import 'support/app_folder.dart';
import 'support/integration_guide.dart';

/// The command as the integration guide gives it to a pipeline and to a
/// person at a keyboard, run as it stands there.
void main() {
  const start = 'dart run noticebird_cli ';

  /// The arguments of every call of the command in the guide's code.
  List<List<String>> calls(String language, {String? section}) => [
    for (final code in guideCode(language, section: section))
      for (final line in code.split('\n'))
        if (line.contains(start))
          line.split(start).last.split('#').first.trim().split(RegExp(r'\s+')),
  ];

  test('the shortest path uploads with one command, which takes its key from '
      'the variable the guide names', () {
    const section = 'The shortest path';
    expect(calls('yaml', section: section), hasLength(1));
    expect(
      guideCode('yaml', section: section).join(),
      contains('$uploadKeyVariable: \${{ secrets.$uploadKeyVariable }}'),
    );
  });

  test('every command in the guide is one the command line takes, for an iOS '
      'and an Android build', () async {
    final all = [...calls('yaml'), ...calls('sh')];
    expect(all, isNotEmpty);
    for (final arguments in all) {
      for (final build in [
        (AppFolder app) => app.buildIos(),
        (AppFolder app) => app.buildAndroid(),
      ]) {
        final app = AppFolder();
        build(app);
        final run = await app.run([
          ...arguments,
          if (!arguments.contains('--dry-run')) '--dry-run',
        ]);
        expect(run.err, isEmpty, reason: '$arguments');
        expect(run.exitCode, 0, reason: '$arguments');
        expect(run.out, contains('Would upload: '), reason: '$arguments');
      }
    }
  });
}
