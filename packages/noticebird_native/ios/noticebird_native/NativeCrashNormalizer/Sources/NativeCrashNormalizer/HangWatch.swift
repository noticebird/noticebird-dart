/// Whether the main thread answers: every decision of the watch, and nothing
/// else. A ping it leaves unanswered for `thresholdMs` is a hang, which began
/// when the ping was sent; a tick more than `lateTickMs` after the one before
/// means that the whole process stood still, so that time counts for nothing.
/// It keeps no clock, thread or file; the collector calls it on its own queue
/// and does what it says.
///
/// Every `nowMs` is of one monotonic clock; only a hang's `startedAtMs` is of
/// the wall clock.
struct HangWatch {
    static let tickIntervalMs: Int64 = 500
    static let thresholdMs: Int64 = 2_000
    static let lateTickMs: Int64 = 1_500
    static let updateIntervalMs: Int64 = 1_000
    static let aliveIntervalMs: Int64 = 5_000
    /// Hang reports of one run (one process, one watch).
    static let maxReports = 3

    /// What a tick asks of the collector.
    struct Tick: Equatable {
        /// The ping to send to the main thread, or nil when one is out.
        var ping: Int?
        /// Whether a sign of life is due.
        var alive: Bool
        /// The open hang to write down now, or nil.
        var hang: OpenHang?
    }

    struct OpenHang: Equatable {
        var startedAtMs: Int64
        var durationMs: Int64
        /// False when the run already has its `maxReports`.
        var reportable: Bool
    }

    /// The end of an open hang; `reported` says whether it becomes a report.
    struct EndedHang: Equatable {
        var startedAtMs: Int64
        var durationMs: Int64
        var reported: Bool
    }

    /// A ping the main thread has not answered yet.
    private struct Ping {
        let id: Int
        let sentAtMs: Int64
        let startedAtMs: Int64
        /// Of the time since `sentAtMs`: when the whole process stood still.
        var stoodStillMs: Int64 = 0
        /// When the hang was last told; nil before its discovery.
        var toldAtMs: Int64?

        func duration(at nowMs: Int64) -> Int64 {
            min(max(nowMs - sentAtMs - stoodStillMs, 0), NativeCrashRecord.maxHangDurationMs)
        }
    }

    private var pings = 0
    private var ping: Ping?
    private var reports = 0
    private var tickedAtMs: Int64?
    private var aliveAtMs: Int64?

    mutating func tick(nowMs: Int64, wallMs: Int64) -> Tick {
        let stoodStillMs = stoodStill(until: nowMs)
        tickedAtMs = nowMs
        if stoodStillMs > 0 {
            // The main thread may have had no time to answer either.
            if ping?.toldAtMs == nil { ping = nil } else { ping?.stoodStillMs += stoodStillMs }
        }
        let alive = aliveAtMs.map { nowMs - $0 >= Self.aliveIntervalMs } ?? true
        if alive { aliveAtMs = nowMs }

        guard var out = ping else {
            pings += 1
            ping = Ping(id: pings, sentAtMs: nowMs, startedAtMs: wallMs)
            return Tick(ping: pings, alive: alive, hang: nil)
        }
        let durationMs = out.duration(at: nowMs)
        let due = out.toldAtMs.map { nowMs - $0 >= Self.updateIntervalMs } ?? (durationMs >= Self.thresholdMs)
        guard due else { return Tick(ping: nil, alive: alive, hang: nil) }
        out.toldAtMs = nowMs
        ping = out
        return Tick(
            ping: nil,
            alive: alive,
            hang: OpenHang(startedAtMs: out.startedAtMs, durationMs: durationMs, reportable: reports < Self.maxReports)
        )
    }

    /// The main thread answered [id] at [nowMs]. Returns the open hang this
    /// ends, or nil when there was none: an answer to a ping the watch
    /// forgot, or one before any tick found it late.
    mutating func answered(_ id: Int, nowMs: Int64) -> EndedHang? {
        guard ping?.id == id else { return nil }
        return end(nowMs: nowMs)
    }

    /// The watch stops: the app went to the background — told on the main
    /// thread, so that answers — or hangs are no longer reported. Returns the
    /// open hang this ends, if any.
    mutating func stop(nowMs: Int64) -> EndedHang? {
        let ended = end(nowMs: nowMs)
        tickedAtMs = nil
        aliveAtMs = nil
        return ended
    }

    private mutating func end(nowMs: Int64) -> EndedHang? {
        guard var out = ping else { return nil }
        ping = nil
        guard out.toldAtMs != nil else { return nil }
        out.stoodStillMs += stoodStill(until: nowMs)
        let durationMs = out.duration(at: nowMs)
        // An answer given before the tick that found it late, but told after.
        let reported = durationMs >= Self.thresholdMs && reports < Self.maxReports
        if reported { reports += 1 }
        return EndedHang(startedAtMs: out.startedAtMs, durationMs: durationMs, reported: reported)
    }

    /// The time since the last tick when that is too long for a running
    /// process, else 0.
    private func stoodStill(until nowMs: Int64) -> Int64 {
        guard let tickedAtMs, nowMs - tickedAtMs > Self.lateTickMs else { return 0 }
        return nowMs - tickedAtMs
    }
}
