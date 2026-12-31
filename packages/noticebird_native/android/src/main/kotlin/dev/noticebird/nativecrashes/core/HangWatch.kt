package dev.noticebird.nativecrashes.core

/**
 * Whether the main thread answers: every decision of the watch, and nothing
 * else. A ping it leaves unanswered for [THRESHOLD_MS] is a hang, which began
 * when the ping was sent; a tick more than [LATE_TICK_MS] after the one before
 * means that the whole process stood still, so that time counts for nothing.
 * It keeps no clock, thread or file; the collector calls it on its own thread
 * and does what it says.
 *
 * Every `nowMs` is of one monotonic clock; only [Tick.hang]'s start is of the
 * wall clock.
 */
internal class HangWatch {
    /** A ping the main thread has not answered yet. */
    private class Ping(val id: Int, val sentAtMs: Long, val startedAtMs: Long) {
        /** Of the time since [sentAtMs]: when the whole process stood still. */
        var stoodStillMs = 0L

        /** When the hang was last told; null before its discovery. */
        var toldAtMs: Long? = null

        fun durationAt(nowMs: Long): Long =
            (nowMs - sentAtMs - stoodStillMs).coerceIn(0, RecordRules.MAX_HANG_MS)
    }

    /** What a tick asks of the collector. */
    class Tick(
        /** The ping to send to the main thread, or null when one is out. */
        val ping: Int?,
        /** Whether a sign of life is due. */
        val alive: Boolean,
        /** The open hang to write down now, or null. */
        val hang: OpenHang?,
    )

    data class OpenHang(
        val startedAtMs: Long,
        val durationMs: Long,
        /** True at the tick that finds the hang: the moment to take its stack. */
        val discovered: Boolean,
        /** False when the run already has its [MAX_REPORTS]. */
        val reportable: Boolean,
    )

    /** The end of an open hang; [reported] says whether it becomes a report. */
    data class EndedHang(val durationMs: Long, val reported: Boolean)

    private var pings = 0
    private var ping: Ping? = null
    private var reports = 0
    private var tickedAtMs: Long? = null
    private var aliveAtMs: Long? = null

    fun tick(nowMs: Long, wallMs: Long): Tick {
        val stoodStillMs = stoodStillUntil(nowMs)
        tickedAtMs = nowMs
        if (stoodStillMs > 0) {
            // The main thread may have had no time to answer either.
            if (ping?.toldAtMs == null) ping = null else ping?.let { it.stoodStillMs += stoodStillMs }
        }
        val alive = aliveAtMs.let { it == null || nowMs - it >= ALIVE_INTERVAL_MS }
        if (alive) aliveAtMs = nowMs

        val out = ping
        if (out == null) {
            val sent = Ping(++pings, nowMs, wallMs).also { ping = it }
            return Tick(sent.id, alive, hang = null)
        }
        val durationMs = out.durationAt(nowMs)
        val toldAtMs = out.toldAtMs
        val due = if (toldAtMs == null) durationMs >= THRESHOLD_MS else nowMs - toldAtMs >= UPDATE_INTERVAL_MS
        if (!due) return Tick(ping = null, alive, hang = null)
        out.toldAtMs = nowMs
        return Tick(
            ping = null,
            alive,
            OpenHang(out.startedAtMs, durationMs, discovered = toldAtMs == null, reportable = reports < MAX_REPORTS),
        )
    }

    /**
     * The main thread answered [id] at [nowMs]. Answers the open hang this
     * ends, or null when there was none: an answer to a ping the watch forgot,
     * or one before any tick found it late.
     */
    fun answered(id: Int, nowMs: Long): EndedHang? {
        if (ping?.id != id) return null
        return end(nowMs)
    }

    /**
     * The watch stops: the app went to the background — told on the main
     * thread, so that answers — or hangs are no longer reported. Answers the
     * open hang this ends, if any.
     */
    fun stop(nowMs: Long): EndedHang? {
        val ended = end(nowMs)
        tickedAtMs = null
        aliveAtMs = null
        return ended
    }

    private fun end(nowMs: Long): EndedHang? {
        val out = ping ?: return null
        ping = null
        if (out.toldAtMs == null) return null
        out.stoodStillMs += stoodStillUntil(nowMs)
        val durationMs = out.durationAt(nowMs)
        // An answer given before the tick that found it late, but told after.
        val reported = durationMs >= THRESHOLD_MS && reports < MAX_REPORTS
        if (reported) reports++
        return EndedHang(durationMs, reported)
    }

    /** The time since the last tick when that is too long for a running process, else 0. */
    private fun stoodStillUntil(nowMs: Long): Long =
        tickedAtMs?.let { nowMs - it }?.takeIf { it > LATE_TICK_MS } ?: 0

    companion object {
        const val TICK_INTERVAL_MS = 500L
        const val THRESHOLD_MS = 2_000L
        const val LATE_TICK_MS = 1_500L
        const val UPDATE_INTERVAL_MS = 1_000L
        const val ALIVE_INTERVAL_MS = 5_000L

        /** Hang reports of one run (one process, one watch). */
        const val MAX_REPORTS = 3
    }
}
