// MemoryPressureBreadcrumbs: a `memory_pressure` step (category `system`,
// level warning) per memory-pressure signal of the binding, at most one a
// minute, through the client's own addBreadcrumb; nothing once disposed.

import 'package:flutter_test/flutter_test.dart';
import 'package:noticebird_flutter/noticebird_flutter.dart';
import 'package:noticebird_flutter/src/memory_pressure_breadcrumbs.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  late NoticebirdClient client;
  late Duration elapsed;
  MemoryPressureBreadcrumbs? observer;

  NoticebirdClient makeClient({
    TypedBreadcrumb? Function(TypedBreadcrumb step)? beforeBreadcrumb,
  }) => NoticebirdClient(
    config: NoticebirdConfig(
      privacyProfile: CrashPrivacyProfile.privacyDefault,
      app: const AppMetadata(
        name: 'test',
        version: '1.0.0',
        build: '1',
        release: 'test@1.0.0+1',
      ),
      platform: const PlatformMetadata(
        platform: CrashPlatform.unknown,
        osVersion: 'test',
        deviceClass: 'test',
      ),
      beforeBreadcrumb: beforeBreadcrumb,
    ),
  );

  MemoryPressureBreadcrumbs observe(NoticebirdClient client) => observer =
      MemoryPressureBreadcrumbs(binding, client, elapsed: () => elapsed);

  void pressure() => binding.handleMemoryPressure();

  setUp(() {
    client = makeClient();
    elapsed = Duration.zero;
  });

  tearDown(() {
    observer?.dispose();
    observer = null;
  });

  test('a signal of the binding is a warning step memory_pressure in '
      'category system', () {
    observe(client);

    pressure();

    final step = client.recentBreadcrumbs.single;
    expect(step.message, 'The system reported memory pressure');
    expect(step.action, 'memory_pressure');
    expect(step.category, 'system');
    expect(step.level, BreadcrumbLevel.warning);
    expect(step.details, isEmpty);
    // A step the protocol takes as it is.
    expect(step.check, returnsNormally);
  });

  test('a burst within a minute is one step; the next minute another', () {
    observe(client);

    pressure();
    elapsed = const Duration(seconds: 10);
    pressure();
    elapsed = const Duration(seconds: 59, milliseconds: 999);
    pressure();
    expect(client.recentBreadcrumbs, hasLength(1));

    // A minute after the step recorded, not after the last signal.
    elapsed = const Duration(minutes: 1);
    pressure();
    expect(client.recentBreadcrumbs, hasLength(2));

    elapsed = const Duration(minutes: 1, seconds: 30);
    pressure();
    expect(client.recentBreadcrumbs, hasLength(2));
  });

  test('the client\'s beforeBreadcrumb sees the step and can leave it '
      'out', () {
    final seen = <TypedBreadcrumb>[];
    client = makeClient(
      beforeBreadcrumb: (step) {
        seen.add(step);
        return null;
      },
    );
    observe(client);

    pressure();

    expect(seen.single.action, 'memory_pressure');
    expect(client.recentBreadcrumbs, isEmpty);
  });

  test('once disposed it records nothing; disposing twice is '
      'harmless', () {
    final observer = observe(client);
    observer
      ..dispose()
      ..dispose();

    pressure();

    expect(client.recentBreadcrumbs, isEmpty);
  });

  test('by default the limit runs on its own clock', () {
    observer = MemoryPressureBreadcrumbs(binding, client);

    pressure();
    pressure();

    expect(client.recentBreadcrumbs, hasLength(1));
  });
}
