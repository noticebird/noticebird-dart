package dev.noticebird.nativecrashes.core

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import java.io.File

/** The files of the hang watch, from discovery to whose report the hang is. */
class HangLifeCycleTest {
    @TempDir
    lateinit var root: File

    private val directory get() = File(root, "v1")
    private var now = 1_758_787_200_000L
    private var runs = 0
    private val frames = listOf(
        RecordFrame.symbol("android.os.BinderProxy.transactNative"),
        RecordFrame.symbol("com.example.Repository.load", 42),
    )

    /** One process: its platform, and its collector as the plugin drives it. */
    private inner class Process(exits: List<ExitReport> = emptyList(), pid: Int = 5000 + runs) {
        val platform = FakePlatform(now, pid).also { it.exits = exits }
        val core = CaptureCore(directory, platform, runIdOf(++runs))
        val runDirectory get() = File(directory, "runs/${core.runId}")

        fun started(hangs: Boolean = true, foreground: Boolean = true) = apply {
            core.start("ui", strict = false, hangs = hangs, diskWrites = false)
            core.setForeground(foreground, platform.elapsed)
        }

        /** Time passes with a tick every 500 ms. */
        fun ticks(count: Int) = repeat(count) {
            pass(HangWatch.TICK_INTERVAL_MS)
            core.tick()
        }

        fun pass(ms: Long) {
            now += ms
            platform.now = now
            platform.elapsed += ms
        }

        fun answer(): Int = core.answered(platform.pings.last(), platform.elapsed)

        /** The main thread stops answering for [ms] and a bit; the watch finds it. */
        fun hangFor(ms: Long) {
            ticks((ms / HangWatch.TICK_INTERVAL_MS).toInt() + 1)
        }

        fun hangFile() = InboxStore(directory) { now }.readHang(core.runId)
    }

    private fun stored() = InboxStore(directory) { now }.stored().map { it.record }

    private fun hangsOf(records: List<NativeCrashRecord>) = records.filter { it.source == RecordSource.HANG_WATCH }

    @Test
    fun `an app that hangs and recovers leaves one report, with its stack, at once`() {
        val process = Process().started()
        process.ticks(1)
        val startedAt = now
        process.ticks(4)
        val open = process.hangFile()!!
        assertTrue(open.reportable)
        assertEquals(2_000L, open.record.durationMs)
        // What the main thread does later is not what it was found in.
        process.platform.stack = emptyArray()
        process.ticks(2)
        assertEquals(3_000L, process.hangFile()!!.record.durationMs)
        assertEquals(emptyList<NativeCrashRecord>(), stored())

        process.pass(250)
        assertEquals(1, process.answer())

        assertNull(process.hangFile())
        assertEquals(1, process.platform.stacksTaken)
        assertEquals(
            NativeCrashRecord(
                kind = RecordKind.HANG,
                source = RecordSource.HANG_WATCH,
                occurredAtMs = startedAt,
                durationMs = 3_250,
                frames = frames,
                runId = process.core.runId,
                pid = process.platform.pid,
                appVersion = "1.4.0",
                appBuild = "140",
                foreground = true,
            ),
            StoredRecord.fromJson(process.core.claim(20).single()).record,
        )
    }

    @Test
    fun `an ANR of the run takes its open hang, and only that one report comes`() {
        val hung = Process().started()
        hung.hangFor(6_000)
        val open = hung.hangFile()!!.record

        val next = Process(
            exits = listOf(exit(ExitReason.ANR, now + 100, pid = 4312, runId = hung.core.runId, trace = AnrTraces.realistic.toByteArray())),
        )
        assertEquals(1, next.core.register())

        val anr = stored().single()
        assertEquals(RecordKind.ANR, anr.kind)
        assertEquals(MainThreadHang(open.occurredAtMs, open.durationMs!!), anr.mainThreadHang)
        assertEquals(13, anr.frames.size)
        assertNull(hung.hangFile())
        // The same exit read again keeps its id, and adds nothing.
        next.started()
        assertEquals(1, stored().size)
    }

    @Test
    fun `an exit without a run id takes the hang of the last run with its process`() {
        val older = Process(pid = 4312).started()
        older.hangFor(2_000)
        val newer = Process(pid = 4312)
        newer.platform.exitsFailure = SecurityException("not now")
        newer.started()
        newer.hangFor(3_000)
        val open = newer.hangFile()!!.record

        val next = Process(exits = listOf(exit(ExitReason.CRASH_NATIVE, now + 1, pid = 4312)))
        next.core.register()

        val (crashes, hangs) = stored().partition { it.kind.isFatal }
        assertEquals(newer.core.runId, crashes.single().runId)
        assertEquals(open.occurredAtMs, crashes.single().mainThreadHang!!.startedAtMs)
        assertEquals(listOf(older.core.runId), hangs.map { it.runId })
    }

    @Test
    fun `a JVM crash during the hang takes it, a crash of another run does not`() {
        val hung = Process().started()
        hung.hangFor(2_000)
        hung.platform.record!!(Thread.currentThread(), IllegalStateException("background"))

        Process(exits = listOf(exit(ExitReason.CRASH_NATIVE, now + 5, pid = 1, runId = runIdOf(77)))).core.register()

        val records = stored()
        assertEquals(hung.core.runId, records.single { it.mainThreadHang != null }.runId)
        assertEquals(RecordSource.JVM, records.single { it.mainThreadHang != null }.source)
        assertEquals(emptyList<NativeCrashRecord>(), hangsOf(records))
    }

    @Test
    fun `the silence after a JVM crash, behind the system's dialog, is no hang of anyone`() {
        // The main thread dies itself, 200 ms after a ping it will not answer.
        val crashed = Process().started()
        crashed.ticks(1)
        crashed.pass(200)
        crashed.platform.record!!(Thread.currentThread(), IllegalStateException("main"))
        crashed.hangFor(46_000)
        assertTrue(crashed.hangFile() != null)

        assertEquals(0, Process().core.register())

        assertNull(stored().single().mainThreadHang)
        assertNull(crashed.hangFile())
    }

    @Test
    fun `a JVM crash during the hang takes it as long as it had lasted by then`() {
        val hung = Process().started()
        hung.hangFor(3_000)
        val open = hung.hangFile()!!.record
        hung.platform.record!!(Thread.currentThread(), IllegalStateException("background"))
        hung.ticks(20)

        Process().core.register()

        assertEquals(MainThreadHang(open.occurredAtMs, 3_000), stored().single().mainThreadHang)
    }

    @Test
    fun `without a report of the system the open hang becomes one of its own, once`() {
        val hung = Process().started()
        hung.hangFor(4_000)
        val open = hung.hangFile()!!.record

        // Swiped away: an exit nobody reports.
        val next = Process(exits = listOf(exit(ExitReason.OTHER, now + 1, runId = hung.core.runId)))
        assertEquals(1, next.core.register())
        assertEquals(listOf(open), stored())
        assertNull(hung.hangFile())
        next.started()
        Process().core.register()
        assertEquals(listOf(open), stored())

        // The system tells of it after all: the crash comes, the hang was told.
        val late = Process(exits = listOf(exit(ExitReason.ANR, now + 2, runId = hung.core.runId)))
        late.core.register()
        assertNull(stored().single { it.kind == RecordKind.ANR }.mainThreadHang)
        assertEquals(1, hangsOf(stored()).size)
    }

    @Test
    fun `the hang waits while the exits cannot be read`() {
        val hung = Process().started()
        hung.hangFor(2_000)

        val next = Process()
        next.platform.exitsFailure = SecurityException("not now")
        next.core.register()
        assertEquals(emptyList<NativeCrashRecord>(), stored())

        next.platform.exitsFailure = null
        next.platform.exits = listOf(exit(ExitReason.ANR, now + 1, runId = hung.core.runId))
        next.started()
        assertEquals(RecordKind.ANR, stored().single().kind)
        assertTrue(stored().single().mainThreadHang != null)
    }

    @Test
    fun `an app killed between the record and the file's removal reports the hang once`() {
        val process = Process().started()
        process.hangFor(2_000)
        process.pass(100)
        // The file as it is when the inbox has the record and it is still there.
        val final = process.hangFile()!!.let { it.copy(record = it.record.copy(durationMs = 2_100)) }
        process.answer()
        assertEquals(listOf(final.record), stored())
        InboxStore(directory) { now }.writeHang(process.core.runId, final)

        assertEquals(0, Process().core.register())
        assertEquals(listOf(final.record), stored())
        assertNull(process.hangFile())
    }

    @Test
    fun `an app killed after the crash took the hang gives it once`() {
        val hung = Process().started()
        hung.hangFor(2_000)
        val file = hung.hangFile()!!
        Process(exits = listOf(exit(ExitReason.ANR, now + 1, runId = hung.core.runId))).core.register()
        val anr = stored()
        InboxStore(directory) { now }.writeHang(hung.core.runId, file)

        Process().core.register()
        assertEquals(anr, stored())
        assertNull(hung.hangFile())
    }

    /** Two runs that ended in a hang, neither settled yet. */
    private fun twoHung(): Pair<Process, Process> {
        val first = Process().started().apply { hangFor(2_000) }
        val second = Process()
        second.platform.exitsFailure = SecurityException("not now")
        return first to second.started().apply { hangFor(3_000) }
    }

    /** Makes every write of the record [recordId] fail, as on a full disk. */
    private fun refuse(recordId: String) = File(directory, "inbox/$recordId.json.tmp/taken").apply {
        parentFile!!.mkdirs()
        writeText("")
    }

    @Test
    fun `a hang that cannot be written costs only itself and stays for the next start`() {
        val (first, second) = twoHung()
        val open = first.hangFile()!!
        val refused = refuse(open.record.recordId)

        val next = Process()
        val started = next.core.start("ui", strict = false, hangs = true, diskWrites = false)

        assertEquals(next.core.runId, started.reply["runId"])
        assertEquals(1, started.added)
        assertEquals(listOf(second.core.runId), stored().map { it.runId })
        assertEquals(open, first.hangFile())

        refused.parentFile!!.deleteRecursively()
        assertEquals(1, Process().core.register())
        assertEquals(setOf(first.core.runId, second.core.runId), stored().map { it.runId }.toSet())
        assertNull(first.hangFile())
    }

    @Test
    fun `a crash that cannot be given its hang costs only that, and gets it at the next start`() {
        val (first, second) = twoHung()
        first.platform.record!!(Thread.currentThread(), IllegalStateException("during the hang"))
        val refused = refuse(stored().single().recordId)

        val next = Process()
        val started = next.core.start("ui", strict = false, hangs = true, diskWrites = false)

        assertEquals(next.core.runId, started.reply["runId"])
        assertEquals(listOf(second.core.runId), hangsOf(stored()).map { it.runId })
        assertNull(stored().single { it.kind.isFatal }.mainThreadHang)

        refused.parentFile!!.deleteRecursively()
        assertEquals(0, Process().core.register())
        assertEquals(first.core.runId, stored().single { it.mainThreadHang != null }.runId)
    }

    @Test
    fun `a file an interrupted write tore costs only itself`() {
        val torn = Process().started()
        torn.hangFor(2_000)
        File(torn.runDirectory, "hang.json").writeText("""{"version":1,"record":{"kind""")
        val interrupted = Process()
        interrupted.platform.exitsFailure = SecurityException("not now")
        interrupted.started()
        interrupted.hangFor(2_000)
        File(interrupted.runDirectory, "hang.json.tmp").writeText("{")

        Process().core.register()

        assertEquals(listOf(interrupted.core.runId), stored().map { it.runId })
        assertNull(torn.hangFile())
    }

    @Test
    fun `after three reports a run's hang is only a crash's`() {
        val process = Process().started()
        repeat(4) { index ->
            process.ticks(1)
            process.ticks(4)
            assertEquals(index < 3, process.hangFile()!!.reportable)
            assertEquals(if (index < 3) 1 else 0, process.answer())
        }
        process.hangFor(2_000)
        Process().core.register()
        assertEquals(3, stored().size)
        assertNull(process.hangFile())
    }

    @Test
    fun `nothing is watched in the background, without hangs, or before a start`() {
        val never = Process()
        never.core.register()
        never.core.setForeground(true, never.platform.elapsed)
        never.hangFor(5_000)
        assertFalse(directory.exists())

        val background = Process().started(foreground = false)
        background.hangFor(5_000)
        val off = Process().started(hangs = false)
        off.hangFor(5_000)
        for (process in listOf(never, background, off)) {
            assertFalse(process.core.isWatching)
            assertEquals(emptyList<Int>(), process.platform.pings)
        }
        assertEquals(listOf("run.json"), background.runDirectory.list()!!.toList())
        assertEquals(listOf("run.json"), off.runDirectory.list()!!.toList())
    }

    @Test
    fun `going to the background ends the hang as lived through`() {
        val process = Process().started()
        process.hangFor(2_000)
        assertEquals(1, process.core.setForeground(false, process.platform.elapsed))
        assertEquals(0, process.answer())
        assertNull(process.hangFile())
        assertEquals(1, stored().size)
        assertFalse(process.core.isWatching)
    }

    @Test
    fun `turning hangs off, by any engine, drops what was measured`() {
        val process = Process().started()
        process.hangFor(2_000)
        process.core.start("ui", strict = false, hangs = false, diskWrites = false)
        assertEquals(0, process.answer())
        process.hangFor(5_000)
        assertNull(process.hangFile())
        assertEquals(emptyList<NativeCrashRecord>(), stored())
    }

    @Test
    fun `with hangs off, the hang an earlier run ended in is a crash's or nobody's`() {
        val killed = Process().started()
        killed.hangFor(2_000)
        val swiped = Process()
        swiped.platform.exitsFailure = SecurityException("not now")
        swiped.started()
        swiped.hangFor(2_000)

        // Registered with the hangs of the state, which are still on.
        Process(exits = listOf(exit(ExitReason.ANR, now + 1, runId = killed.core.runId))).core.register()
        assertEquals(listOf(swiped.core.runId), hangsOf(stored()).map { it.runId })

        val later = Process().started()
        later.hangFor(2_000)
        InboxStore(directory) { now }.let { it.writeState(it.readState().copy(hangs = false)) }
        Process().core.register()
        assertNull(later.hangFile())
        assertEquals(2, stored().size)
        assertTrue(stored().single { it.kind == RecordKind.ANR }.mainThreadHang != null)
    }

    @Test
    fun `a second engine's start neither restarts the watch nor settles its own hang`() {
        val process = Process().started()
        process.ticks(1)
        val startedAt = now
        process.ticks(4)
        process.core.start("ui", strict = false, hangs = true, diskWrites = false)
        process.ticks(2)
        assertEquals(startedAt, process.hangFile()!!.record.occurredAtMs)
        assertEquals(3_000L, process.hangFile()!!.record.durationMs)
        assertEquals(emptyList<NativeCrashRecord>(), stored())
    }

    @Test
    fun `after the last engine's stop nothing is watched, and a hang then is nobody's`() {
        val process = Process().started()
        process.core.start("other", strict = false, hangs = true, diskWrites = false)
        assertEquals(0, process.core.stop("ui", process.platform.elapsed))
        assertTrue(process.core.isWatching, "the other engine still wants the watch")
        process.ticks(1)
        assertEquals(0, process.answer())

        process.core.stop("other", process.platform.elapsed)
        val pings = process.platform.pings.size
        val alive = File(process.runDirectory, "alive.json").readText()
        process.hangFor(6_000)
        assertFalse(process.core.isWatching)
        assertEquals(pings, process.platform.pings.size)
        assertEquals(alive, File(process.runDirectory, "alive.json").readText())
        assertNull(process.hangFile())
        assertEquals(emptyList<NativeCrashRecord>(), stored())

        process.started()
        process.hangFor(2_000)
        assertTrue(process.hangFile() != null, "a new start watches again")
    }

    @Test
    fun `stop ends an open hang as lived through and keeps the reports, a crash after it included`() {
        val process = Process().started()
        process.hangFor(2_000)
        assertEquals(1, process.core.stop("ui", process.platform.elapsed))
        assertEquals(0, process.answer())
        assertNull(process.hangFile())
        process.platform.record!!(Thread.currentThread(), IllegalStateException("after close"))

        Process().started()
        assertEquals(
            setOf(RecordSource.HANG_WATCH, RecordSource.JVM),
            stored().map { it.source }.toSet(),
        )
        assertTrue(InboxStore(directory) { now }.readState().hangs)
    }

    @Test
    fun `disable in the middle of a hang leaves nothing and writes nothing after`() {
        val process = Process().started()
        process.hangFor(2_000)
        process.core.disable()
        assertEquals(0, process.answer())
        process.hangFor(6_000)
        assertEquals(listOf("state.json"), directory.tree())
    }

    @Test
    fun `the watch makes no directory for a run that has none`() {
        val process = Process().started()
        process.runDirectory.deleteRecursively()
        process.hangFor(6_000)
        assertFalse(process.runDirectory.exists())
        assertEquals(1, process.answer(), "the hang itself is still reported")
    }

    @Test
    fun `the sign of life is the wall clock of the last beat`() {
        val process = Process().started()
        process.ticks(1)
        val first = now
        val alive = File(process.runDirectory, "alive.json")
        assertEquals("""{"aliveAtMs":$first,"version":1}""", alive.readText())
        process.ticks(9)
        assertEquals("""{"aliveAtMs":$first,"version":1}""", alive.readText())
        process.ticks(1)
        assertEquals("""{"aliveAtMs":$now,"version":1}""", alive.readText())
    }

    @Test
    fun `a dormant run watches nothing and leaves the hang of an earlier run for a start`() {
        val hung = Process().started()
        hung.platform.record!!(Thread.currentThread(), IllegalStateException("kept in the inbox"))
        InboxStore(directory) { now }.claim(20)
        hung.hangFor(2_000)
        InboxStore(directory) { now }.let { it.writeState(it.readState().copy(unconfirmedRuns = 3)) }

        val dormant = Process()
        dormant.core.register()
        dormant.core.setForeground(true, dormant.platform.elapsed)
        dormant.hangFor(5_000)
        assertFalse(dormant.core.isWatching)
        assertTrue(hung.hangFile() != null)

        dormant.started()
        assertTrue(dormant.core.isWatching)
        assertNull(hung.hangFile())
        assertEquals(listOf(hung.core.runId), hangsOf(stored()).map { it.runId })
    }
}
