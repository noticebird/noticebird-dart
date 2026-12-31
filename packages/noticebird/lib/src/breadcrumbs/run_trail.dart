import 'dart:math';

import 'package:noticebird_protocol/noticebird_protocol.dart';

import '../protocol/text_sanitizer.dart';

/// The steps a native crash of this run would carry.
///
/// Unlike an event's trail it is the run's: a step an earlier event carried
/// stays, since the crash is read on its own. The newest [stepsPerAction]
/// steps of each of the [reservedActions] actions seen last come before
/// older steps, so one action that repeats without end (a state holder in a
/// loop) never pushes out the last known state of the others.
final class RunTrail {
  RunTrail({required this.maxSteps});

  /// The most bytes the steps take together: what the collector's file of
  /// 16 KiB leaves beside the app's metadata and its diagnostics.
  static const maxBytes = 10240;
  static const reservedActions = 10;
  static const stepsPerAction = 2;

  final int maxSteps;

  final List<_Recorded> _newest = [];

  /// By action, the one seen longest ago first; each list oldest first.
  final Map<String, List<_Recorded>> _byAction = {};
  int _recorded = 0;

  void add(TypedBreadcrumb step) {
    final recorded = (order: _recorded++, step: step);
    _newest.add(recorded);
    if (_newest.length > maxSteps) _newest.removeAt(0);
    final action = step.action;
    if (action == null) return;
    final kept = _byAction.remove(action) ?? [];
    kept.add(recorded);
    if (kept.length > stepsPerAction) kept.removeAt(0);
    _byAction[action] = kept;
    if (_byAction.length > reservedActions) {
      _byAction.remove(_byAction.keys.first);
    }
  }

  void clear() {
    _newest.clear();
    _byAction.clear();
  }

  /// The steps, oldest first, each made by [sanitize], and what was left out
  /// of them: a refused step, and one there was no room for.
  ({List<TypedBreadcrumb> steps, BreadcrumbDrops drops}) read(
    SanitizedBreadcrumb Function(TypedBreadcrumb step) sanitize,
  ) {
    final kept = <({int order, TypedBreadcrumb step, int detailsDropped})>[];
    var stepsDropped = 0;
    // `[` and `]`; each step then adds its own bytes and a comma.
    var bytes = 2;
    for (final (:order, :step) in _byPriority()) {
      final made = sanitize(step);
      final safe = made.step;
      final size = safe == null ? 0 : safe.encodedBytes + 1;
      if (safe == null || kept.length == maxSteps || bytes + size > maxBytes) {
        stepsDropped++;
        continue;
      }
      bytes += size;
      kept.add((order: order, step: safe, detailsDropped: made.detailsDropped));
    }
    kept.sort((a, b) => a.order.compareTo(b.order));
    return (
      steps: List.unmodifiable([for (final item in kept) item.step]),
      drops: BreadcrumbDrops(
        detailsDropped: kept.fold(0, (sum, item) => sum + item.detailsDropped),
        stepsDropped: stepsDropped,
      ),
    );
  }

  /// Every step kept, once: the newest of each action, then the one before
  /// it, then the rest, newest first.
  Iterable<_Recorded> _byPriority() {
    final actions = _byAction.values.toList().reversed;
    final longest = actions.fold(0, (most, kept) => max(most, kept.length));
    final ordered = {
      for (var back = 1; back <= longest; back++)
        for (final kept in actions)
          if (kept.length >= back) kept[kept.length - back],
      ..._newest.reversed,
    };
    return ordered;
  }
}

typedef _Recorded = ({int order, TypedBreadcrumb step});
