import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'blocs.dart';
import 'ffi_crashes.dart' if (dart.library.js_interop) 'ffi_crashes_web.dart';

/// Every event this run delivered, as the wire carries it, newest last, when
/// the lab shows them (`main_on_screen.dart`); null when they go to Noticebird.
final delivered = ValueNotifier<List<Map<String, dynamic>>?>(null);

/// The first page: a note, whose text no report holds, the ways to end a run,
/// and what arrived of the runs before.
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _note = NoteCubit();

  @override
  void dispose() {
    _note.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LabPage(
    title: 'Native crash lab',
    children: [
      TextField(
        onChanged: _note.write,
        decoration: const InputDecoration(
          labelText: 'A note',
          helperText: 'A report says that it changed, never what it says.',
        ),
      ),
      FilledButton(
        onPressed: () => Navigator.pushNamed(context, '/crashes'),
        child: const Text('Crashes'),
      ),
      FilledButton(
        onPressed: () => Navigator.pushNamed(context, '/hangs'),
        child: const Text('Hangs'),
      ),
      ValueListenableBuilder(
        valueListenable: delivered,
        builder: (context, events, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(switch (events) {
              null => 'Reports go to your project in Noticebird.',
              [] => 'Delivered this run: nothing yet.',
              _ => 'Delivered this run:',
            }, style: Theme.of(context).textTheme.titleMedium),
            for (final event in events?.reversed ?? const Iterable.empty())
              EventTile(event: event),
          ],
        ),
      ),
    ],
  );
}

/// Deliberate native crashes. Each kills the process, and its report arrives
/// on the next launch.
class CrashesPage extends StatefulWidget {
  const CrashesPage({super.key});

  @override
  State<CrashesPage> createState() => _CrashesPageState();
}

class _CrashesPageState extends State<CrashesPage> {
  final _lab = LabBloc();

  @override
  void dispose() {
    _lab.close();
    super.dispose();
  }

  Widget _crash(String label, void Function() run) => FilledButton(
    onPressed: () => _lab.add(TriggerChosen(run)),
    child: Text(label),
  );

  @override
  Widget build(BuildContext context) => LabPage(
    title: 'Crashes',
    children: [
      if (kIsWeb)
        const Text('The web has no native crashes: the collector is inert.')
      else ...[
        _crash('abort() through dart:ffi (SIGABRT)', ffiAbort),
        _crash('Write to address 0 (SIGSEGV)', ffiNullWrite),
      ],
      if (defaultTargetPlatform == TargetPlatform.android)
        _crash('Uncaught JVM exception', NativeLab.jvmException),
      if (defaultTargetPlatform == TargetPlatform.iOS)
        _crash('Uncaught Objective-C exception', NativeLab.objcException),
    ],
  );
}

/// Deliberate hangs of the main thread, which runs Dart too.
class HangsPage extends StatefulWidget {
  const HangsPage({super.key});

  @override
  State<HangsPage> createState() => HangsPageState();
}

class HangsPageState extends State<HangsPage> {
  final lab = LabBloc();

  @override
  void dispose() {
    lab.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LabPage(
    title: 'Hangs',
    children: [
      FilledButton(
        onPressed: () => lab.add(const LoopChosen()),
        child: const Text('Loop in Dart without end'),
      ),
      if (!kIsWeb)
        FilledButton(
          onPressed: () =>
              lab.add(const TriggerChosen(NativeLab.blockMainThread)),
          child: Text(
            'Block the main thread for '
            '${defaultTargetPlatform == TargetPlatform.iOS ? 5 : 30} s',
          ),
        ),
    ],
  );
}

class LabPage extends StatelessWidget {
  const LabPage({required this.title, required this.children, super.key});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title)),
    body: ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: children.length,
      separatorBuilder: (context, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) => children[index],
    ),
  );
}

class EventTile extends StatelessWidget {
  const EventTile({required this.event, super.key});

  /// The event as the wire carries it.
  final Map<String, dynamic> event;

  @override
  Widget build(BuildContext context) {
    final exception = event['exception'] as Map<String, dynamic>;
    final native = event['native'] as Map<String, dynamic>?;
    final breadcrumbs = event['breadcrumbs'] as List? ?? const [];
    return Card(
      child: ListTile(
        title: Text(exception['type'] as String),
        subtitle: Text(
          [
            exception['sanitizedMessage'],
            if (native != null)
              '${native['kind']} · ${native['source']} · '
                  '${(native['frames'] as List? ?? const []).length} frames',
            'session ${event['sessionId']}',
            '${event['routeTemplate']} · ${breadcrumbs.length} breadcrumbs · '
                '${event['occurredAt']}',
          ].join('\n'),
        ),
        isThreeLine: true,
      ),
    );
  }
}

/// The example app's own native code (`MainActivity`, `AppDelegate`), never
/// the plugin's.
abstract final class NativeLab {
  static const _channel = MethodChannel('noticebird_native_example/lab');

  /// An uncaught exception on the Android main thread.
  static void jvmException() => _channel.invokeMethod<void>('jvmException');

  /// An uncaught `NSException` on the iOS main thread.
  static void objcException() => _channel.invokeMethod<void>('objcException');

  /// Blocks the main thread, 30 seconds on Android and 5 on iOS: a hang, and
  /// on Android an ANR once the screen is touched.
  static void blockMainThread() =>
      _channel.invokeMethod<void>('blockMainThread');
}
