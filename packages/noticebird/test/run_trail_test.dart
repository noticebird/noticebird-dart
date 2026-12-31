import 'package:noticebird/src/breadcrumbs/run_trail.dart';
import 'package:noticebird/src/protocol/text_sanitizer.dart';
import 'package:noticebird_protocol/noticebird_protocol.dart';
import 'package:test/test.dart';

TypedBreadcrumb _step(String message, {String? action}) => TypedBreadcrumb(
  at: DateTime.utc(2026, 12, 31),
  message: message,
  action: action,
);

SanitizedBreadcrumb _sanitize(TypedBreadcrumb step) =>
    sanitizeBreadcrumb(step, strict: false);

void main() {
  List<String> messages(RunTrail trail) => [
    for (final step in trail.read(_sanitize).steps) step.message,
  ];

  test('one action that repeats without end leaves the last two steps of the '
      'others', () {
    final trail = RunTrail(maxSteps: 50)
      ..add(_step('B 1', action: 'bloc.B'))
      ..add(_step('B 2', action: 'bloc.B'))
      ..add(_step('B 3', action: 'bloc.B'));
    for (var index = 0; index < 200; index++) {
      trail.add(_step('A $index', action: 'bloc.A'));
    }

    final read = trail.read(_sanitize);
    expect(messages(trail), [
      'B 2',
      'B 3',
      for (var index = 152; index < 200; index++) 'A $index',
    ]);
    expect(read.drops, const BreadcrumbDrops(stepsDropped: 2));
  });

  test('the ten actions seen last are kept, not the ten seen first', () {
    final trail = RunTrail(maxSteps: 50);
    for (var action = 0; action < 12; action++) {
      trail.add(_step('of $action', action: 'bloc.b$action'));
    }
    for (var index = 0; index < 50; index++) {
      trail.add(_step('later'));
    }
    expect(messages(trail).where((message) => message != 'later'), [
      for (var action = 2; action < 12; action++) 'of $action',
    ]);
  });

  test('the steps fit their bytes: the newest of each action first, then the '
      'newest steps', () {
    final trail = RunTrail(maxSteps: 50)
      ..add(_step('quiet', action: 'bloc.quiet'));
    for (var index = 0; index < 60; index++) {
      trail.add(_step('$index'.padRight(200, 'é'), action: 'bloc.busy'));
    }
    final read = trail.read(_sanitize);
    expect(
      TypedBreadcrumb.trailBytes(read.steps),
      lessThanOrEqualTo(RunTrail.maxBytes),
    );
    expect(read.steps.first.message, 'quiet');
    expect(read.steps.last.message, startsWith('59'));
    expect(read.drops.stepsDropped, 51 - read.steps.length);
  });

  test('clear forgets the reserved steps too', () {
    final trail = RunTrail(maxSteps: 50)
      ..add(_step('before', action: 'bloc.B'))
      ..clear()
      ..add(_step('after'));
    expect(messages(trail), ['after']);
  });
}
