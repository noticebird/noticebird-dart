/// The example app of `noticebird_native`: a native crash lab, on the shortest
/// path of the integration guide (`docs/integration.md`). The marked regions
/// are the guide's own code, word for word; `test/shortest_path_test.dart`
/// holds the two together.
library;

import 'package:material_ui/material_ui.dart';

import 'crash_lab.dart';

// #region start
import 'package:bloc/bloc.dart';
import 'package:noticebird_bloc/noticebird_bloc.dart';
import 'package:noticebird_flutter/noticebird_flutter.dart';
import 'package:noticebird_native/noticebird_native.dart';

Future<void> main() async {
  await NoticebirdFlutter.start(
    apiUrl: CrashHttpTransport.hostedApiUrl,
    publishableKey: 'noticebird_pk_example00000000000000000', // your project's
    appName: 'my_app',
    appPackages: {'my_app'}, // the name in your pubspec.yaml
    nativeCrashes: NativeCrashCapture(),
  );
  Bloc.observer = NoticebirdBlocObserver(); // before the first bloc is made
  runApp(const MyApp());
}
// #endregion

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Native crash lab',
    theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.deepOrange),
    // #region navigator
    navigatorObservers: [
      NoticebirdNavigatorObserver(tracksRouteTemplate: true),
    ],
    // #endregion
    routes: {
      '/': (context) => const HomePage(),
      '/crashes': (context) => const CrashesPage(),
      '/hangs': (context) => const HangsPage(),
    },
  );
}
