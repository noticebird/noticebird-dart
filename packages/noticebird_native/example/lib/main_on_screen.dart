import 'dart:convert';

import 'package:http/http.dart';
import 'package:http/testing.dart';

import 'crash_lab.dart';
import 'main.dart' as app;

/// The same app with nothing sent: what the SDK would post is shown on the
/// lab's first page instead, for a device smoke without a Noticebird project.
///
/// `flutter run --profile -t lib/main_on_screen.dart`
Future<void> main() {
  delivered.value = const [];
  return runWithClient(
    app.main,
    () => MockClient((request) async {
      delivered.value = [
        ...?delivered.value,
        jsonDecode(request.body) as Map<String, dynamic>,
      ];
      return Response('', 202);
    }),
  );
}
