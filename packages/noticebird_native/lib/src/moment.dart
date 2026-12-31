/// The moment [value] gives in milliseconds since the epoch, or null when it
/// is none a report can carry, which costs only the moment.
DateTime? momentFromEpochMs(Object? value) =>
    value is int && value >= 0 && value <= _lastMomentMs
    ? DateTime.fromMillisecondsSinceEpoch(value, isUtc: true)
    : null;

/// The end of the year 9999, the last a timestamp of the protocol can name.
const _lastMomentMs = 253402300799999;
