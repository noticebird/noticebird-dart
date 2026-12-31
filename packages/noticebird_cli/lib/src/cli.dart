import 'dart:io';

import 'package:args/args.dart';
import 'package:noticebird/noticebird.dart';

import 'debug_file_api.dart';
import 'failure.dart';
import 'shipped_build.dart';
import 'upload_symbols.dart';
import 'web.dart';

/// The variable that holds the upload key: an argument would show in lists
/// of processes and in the log of a pipeline.
const uploadKeyVariable = 'NOTICEBIRD_UPLOAD_KEY';

const _command = 'upload-symbols';
const _usageError = 64;

/// Runs the command line and answers its exit code: 0 when every symbol file
/// is on the server, 1 when one is not, 64 when it was asked wrongly.
Future<int> runCli(
  List<String> arguments, {
  required Map<String, String> environment,
  required Directory directory,
  required void Function(String line) out,
  required void Function(String line) err,
  Pace pace = const Pace(),
}) async {
  final command = _options();
  final parser = ArgParser()
    ..addFlag('help', abbr: 'h', negatable: false)
    ..addCommand(_command, command);
  final UploadSymbolsRequest request;
  try {
    final parsed = parser.parse(arguments);
    final options = parsed.command;
    if (parsed.flag('help') || (options?.flag('help') ?? false)) {
      out(_usage(command));
      return 0;
    }
    if (options == null) throw const CliFailure('Name a command.');
    // What stands there is not shown: it may be a key.
    if (options.rest.isNotEmpty) {
      throw const CliFailure('$_command takes options only.');
    }
    request = _request(options, environment, directory, pace);
  } on FormatException catch (error) {
    err('${error.message}\n\n${_usage(command)}');
    return _usageError;
  } on CliFailure catch (failure) {
    err('$failure\n\n${_usage(command)}');
    return _usageError;
  }
  try {
    return await uploadSymbols(request, out: out, err: err) ? 0 : 1;
  } on CliFailure catch (failure) {
    err(failure.message);
  } on FileSystemException catch (error) {
    // Without the path, which may name a person.
    err('A file could not be used: ${error.osError?.message ?? error.message}');
  }
  return 1;
}

ArgParser _options() => ArgParser()
  ..addMultiOption(
    'platform',
    allowed: [for (final platform in MobilePlatform.values) platform.name],
    help:
        'A platform that must have a build here. Without it, every one that '
        'has one is done.',
  )
  ..addMultiOption(
    'artifact',
    valueHelp: 'path',
    splitCommas: false,
    help:
        'The app as it is shipped (.xcarchive, .ipa, .app, .aab, .apk), when '
        'it is not where Flutter puts it or an older one lies beside it.',
  )
  ..addMultiOption(
    'symbols',
    valueHelp: 'path',
    splitCommas: false,
    help:
        'A folder or archive with symbols outside the build folder, such as '
        'the one given to --split-debug-info.',
  )
  ..addMultiOption(
    'accept-missing',
    valueHelp: 'name',
    help:
        'A binary that may go without symbols because its maker has none, by '
        'its file name (libexample.so).',
  )
  ..addOption(
    'api-url',
    valueHelp: 'url',
    defaultsTo: '${CrashHttpTransport.hostedApiUrl}',
    help: 'The Noticebird API.',
  )
  ..addOption(
    'timeout',
    valueHelp: 'minutes',
    defaultsTo: '30',
    help: 'How long the command may take.',
  )
  ..addFlag(
    'dry-run',
    negatable: false,
    help:
        'Say what would be uploaded and what is missing, without a key and '
        'without sending anything.',
  )
  ..addFlag('help', abbr: 'h', negatable: false, help: 'Show this.');

String _usage(ArgParser options) =>
    'Uploads every symbol file of a release build to Noticebird, and fails '
    'when one is missing.\n\n'
    'Usage: dart run noticebird_cli $_command [options]\n\n'
    'Run it in the folder of the app, after the build, with the project\'s '
    'upload key in $uploadKeyVariable.\n\n'
    '${options.usage}';

UploadSymbolsRequest _request(
  ArgResults options,
  Map<String, String> environment,
  Directory directory,
  Pace pace,
) {
  final minutes = int.tryParse(options.option('timeout')!);
  if (minutes == null || minutes < 1) {
    throw const CliFailure('--timeout takes a number of minutes.');
  }
  return UploadSymbolsRequest(
    directory: directory,
    environment: environment,
    server: options.flag('dry-run')
        ? null
        : (
            apiUrl: _apiUrl(options.option('api-url')!),
            key: _uploadKey(environment[uploadKeyVariable] ?? ''),
          ),
    platforms: {
      for (final name in options.multiOption('platform'))
        MobilePlatform.values.byName(name),
    },
    artifacts: options.multiOption('artifact'),
    symbols: options.multiOption('symbols'),
    accepted: options.multiOption('accept-missing').toSet(),
    timeout: Duration(minutes: minutes),
    pace: pace,
  );
}

Uri _apiUrl(String text) {
  final url = Uri.tryParse(text);
  if (url == null ||
      !isPrivateRoute(url) ||
      url.hasQuery ||
      url.hasFragment ||
      url.userInfo.isNotEmpty) {
    throw const CliFailure(
      '--api-url takes the https address of a Noticebird API: the upload key '
      'is a secret.',
    );
  }
  final path = url.path.replaceFirst(RegExp(r'/+$'), '');
  if (path.endsWith('/v1')) {
    throw const CliFailure('--api-url goes without the /v1 of its routes.');
  }
  return url.replace(path: path);
}

/// A key as the platform makes them: its kind stands between the prefix and
/// the secret.
final _key = RegExp(r'^[a-z][a-z0-9]*_(sk|pk)_[A-Za-z0-9_-]+$');

String _uploadKey(String key) => switch (_key.firstMatch(key.trim())?[1]) {
  'sk' => key.trim(),
  'pk' => throw const CliFailure(
    '$uploadKeyVariable holds a publishable key, the one an app sends its '
    'reports with. Uploading takes the project\'s upload key '
    '(noticebird_sk_…).',
  ),
  _ => throw const CliFailure(
    'Put the project\'s upload key (noticebird_sk_…) in $uploadKeyVariable.',
  ),
};
