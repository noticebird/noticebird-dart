package dev.noticebird.nativecrashes.core

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Test

/** The decisions of the hang watch, over a clock the test moves. */
class HangWatchTest {
    private val watch = HangWatch()
    private var now = 10_000L
    private var wall = 1_758_787_200_000L

    private fun tick(afterMs: Long = HangWatch.TICK_INTERVAL_MS): HangWatch.Tick {
        now += afterMs
        wall += afterMs
        return watch.tick(now, wall)
    }

    /** The ticks of a main thread that does not answer, until one finds the hang. */
    private fun hangUntilFound(): HangWatch.OpenHang {
        repeat(100) { tick().hang?.let { return it } }
        throw AssertionError("no hang found")
    }

    @Test
    fun `a main thread that answers every ping is pinged each tick and never hangs`() {
        repeat(20) {
            val tick = tick()
            assertNotNull(tick.ping)
            assertNull(tick.hang)
            assertNull(watch.answered(tick.ping!!, now + 499))
        }
    }

    @Test
    fun `a ping unanswered for 2 seconds is a hang that began when it was sent`() {
        val ping = tick().ping!!
        val startedAt = wall
        repeat(3) { assertNull(tick().hang) }

        assertEquals(HangWatch.OpenHang(startedAt, 2_000, discovered = true, reportable = true), tick().hang)
        assertNull(tick().hang, "told once a second")
        assertEquals(HangWatch.OpenHang(startedAt, 3_000, discovered = false, reportable = true), tick().hang)
        assertEquals(HangWatch.EndedHang(3_250, reported = true), watch.answered(ping, now + 250))
        assertNotNull(tick().ping, "the next tick asks again")
    }

    @Test
    fun `an answer before a tick finds it late is no hang`() {
        val ping = tick().ping!!
        repeat(3) { tick() }
        assertNull(watch.answered(ping, now + 400))
    }

    @Test
    fun `an answer given under 2 seconds but told after the discovery reports nothing`() {
        val ping = tick().ping!!
        val sentAt = now
        hangUntilFound()

        assertEquals(HangWatch.EndedHang(1_999, reported = false), watch.answered(ping, sentAt + 1_999))
        // It took none of the run's reports.
        repeat(HangWatch.MAX_REPORTS) {
            val next = tick().ping!!
            hangUntilFound()
            assertEquals(true, watch.answered(next, now)!!.reported)
        }
    }

    @Test
    fun `a process that stood still is no hang, and is asked again`() {
        val ping = tick().ping!!
        repeat(3) { tick() }

        val after = tick(afterMs = 3_600_000)

        assertNull(after.hang)
        assertNotNull(after.ping)
        assertNull(watch.answered(ping, now), "the forgotten ping")
        repeat(3) { assertNull(tick().hang) }
        assertEquals(2_000, tick().hang!!.durationMs)
    }

    @Test
    fun `an open hang does not count the time its process stood still`() {
        val ping = tick().ping!!
        hangUntilFound()

        assertEquals(2_000, tick(afterMs = 60_000).hang!!.durationMs)
        tick()
        assertEquals(3_000, tick().hang!!.durationMs)
        // Stopped again, and answered before the tick after it.
        assertEquals(HangWatch.EndedHang(3_000, reported = true), watch.answered(ping, now + 60_000))
    }

    @Test
    fun `a wall clock that jumps changes no duration`() {
        tick()
        val startedAt = wall
        wall -= 86_400_000
        assertEquals(HangWatch.OpenHang(startedAt, 2_000, discovered = true, reportable = true), hangUntilFound())
    }

    @Test
    fun `stopping ends an open hang and forgets a ping, and the gap until it runs again is not late`() {
        val ping = tick().ping!!
        hangUntilFound()
        assertEquals(HangWatch.EndedHang(2_100, reported = true), watch.stop(now + 100))
        assertNull(watch.answered(ping, now + 200))
        assertNull(watch.stop(now + 300))

        val pending = tick(afterMs = 100_000).ping!!
        assertNull(watch.stop(now))
        assertNull(watch.answered(pending, now + 5_000))
    }

    @Test
    fun `after three reports a hang is still told, for a crash only`() {
        repeat(HangWatch.MAX_REPORTS) {
            val ping = tick().ping!!
            assertEquals(true, hangUntilFound().reportable)
            assertEquals(true, watch.answered(ping, now)!!.reported)
        }
        val ping = tick().ping!!
        assertEquals(false, hangUntilFound().reportable)
        assertEquals(false, watch.answered(ping, now)!!.reported)
    }

    @Test
    fun `a sign of life is due at the first tick and every 5 seconds, also in a hang`() {
        val due = (1..31).filter { tick().alive }
        assertEquals(listOf(1, 11, 21, 31), due)
        watch.stop(now)
        assertEquals(true, tick().alive)
    }

    @Test
    fun `a hang is no longer than the protocol takes`() {
        tick()
        repeat(1_300) { tick() }
        assertEquals(RecordRules.MAX_HANG_MS, (1..2).firstNotNullOf { tick().hang }.durationMs)
    }
}
