import 'package:flutter/widgets.dart';
import 'package:noticebird/noticebird.dart';

/// Records the system's memory pressure in the client's trail: one
/// breadcrumb `memory_pressure` (category `system`, level warning) per
/// signal, at most one per [interval].
///
/// The signal is `WidgetsBindingObserver.didHaveMemoryPressure`: Android's
/// `onTrimMemory` and `onLowMemory`, iOS's `didReceiveMemoryWarning`.
/// Android trims in bursts, a level after a level, so the signals within
/// [interval] of the last recorded one are left out. The step goes through
/// the client's `addBreadcrumb`, its `beforeBreadcrumb` and its
/// sanitization, like every other.
final class MemoryPressureBreadcrumbs with WidgetsBindingObserver {
  /// Observes the binding for the client until [dispose]. [elapsed] is a
  /// monotonic clock, so a change of the wall clock moves no limit; by
  /// default it counts from now.
  MemoryPressureBreadcrumbs(
    this._binding,
    this._client, {
    Duration Function()? elapsed,
  }) : _elapsed = elapsed ?? _stopwatch() {
    _binding.addObserver(this);
  }

  /// The least time between two recorded signals.
  static const interval = Duration(minutes: 1);

  /// The step's action.
  static const action = 'memory_pressure';

  /// The step's category.
  static const category = 'system';

  /// The step's message.
  static const message = 'The system reported memory pressure';

  final WidgetsBinding _binding;
  final NoticebirdClient _client;
  final Duration Function() _elapsed;
  Duration? _lastRecorded;

  @override
  void didHaveMemoryPressure() {
    final now = _elapsed();
    final last = _lastRecorded;
    if (last != null && now - last < interval) return;
    _lastRecorded = now;
    _client.addBreadcrumb(
      message,
      action: action,
      category: category,
      level: BreadcrumbLevel.warning,
    );
  }

  /// Stops observing. Idempotent.
  void dispose() => _binding.removeObserver(this);
}

Duration Function() _stopwatch() {
  final stopwatch = Stopwatch()..start();
  return () => stopwatch.elapsed;
}
