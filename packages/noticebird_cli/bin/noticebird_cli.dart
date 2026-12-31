import 'dart:io';

import 'package:noticebird_cli/src/cli.dart';

Future<void> main(List<String> arguments) async {
  exitCode = await runCli(
    arguments,
    environment: Platform.environment,
    directory: Directory.current,
    out: stdout.writeln,
    err: stderr.writeln,
  );
}
