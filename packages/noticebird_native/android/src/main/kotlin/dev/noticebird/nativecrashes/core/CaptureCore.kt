package dev.noticebird.nativecrashes.core

import java.io.File
import java.io.IOException

/** What the core needs from the platform; the framework adapter implements it. */
internal interface CapturePlatform {
    val pid: Int

    fun nowMs(): Long

    /** A clock that never jumps and stands still while the device sleeps. */
    fun elapsedMs(): Long

    /** Asks the main thread to answer [ping] through [CaptureCore.answered]. */
    fun pingMainThread(ping: Int)

    /** The main thread's stack, taken from the collector's thread. */
    fun mainThreadStack(): Array<StackTraceElement>

    /** The installed app, read once per process. */
    fun describeApp(): AppDescription

    /** `ActivityManager.setProcessStateSummary(runId)` (API 30+; no-op below). */
    fun setProcessStateSummary(runId: String)

    /** `getHistoricalProcessExitReasons(packageName, 0, 0)` (API 30+; empty below). */
    fun historicalExits(): List<ExitReport>

    /** Installs the chaining JVM handler once per process, recording through [record]. */
    fun installUncaughtExceptionHandler(record: (Thread, Throwable) -> Unit)
}

/** The app as `run.json` and the normalizer need it. */
internal data class AppDescription(
    val appVersion: String?,
    val appBuild: String?,
    val debugBuild: Boolean,
    val paths: AppPaths,
)

/**
 * This process's collector (the native contract): registration, the channel's
 * `start` / `claim` / `settle` / `stop` / `disable`, the exit reader, the hang watch and
 * the JVM handler's record. Framework-free; the plugin calls it on one serial
 * thread, except [recordUncaught], which runs on the crashing thread.
 */
internal class CaptureCore(
    directory: File,
    private val platform: CapturePlatform,
    /** This process's run id: 32 lowercase hex characters. */
    val runId: String,
) {
    init {
        require(RecordRules.RUN_ID.matches(runId)) { "runId" }
    }

    val store = InboxStore(directory, platform::nowMs)
    private val startedAtMs = platform.nowMs()
    private val app by lazy { platform.describeApp() }
    private val normalizer by lazy { RecordNormalizer(app.paths) }
    private val run by lazy {
        RunRecord(
            runId = runId,
            pid = platform.pid,
            startedAtMs = startedAtMs,
            appVersion = app.appVersion?.takeIf { it.isNotEmpty() },
            appBuild = app.appBuild?.takeIf { it.isNotEmpty() },
            debugBuild = app.debugBuild,
        )
    }

    /** Non-null while recording is enabled: what the JVM handler needs. */
    @Volatile
    private var recording: Recording? = null

    /** Built before the handler can run, so a crash never waits on `PackageManager`. */
    private class Recording(val strict: Boolean, val hangs: Boolean, val normalizer: RecordNormalizer)

    private val hangWatch = HangWatch()
    private var foreground = false

    /** The engines that started and did not stop since. */
    private val engines = mutableSetOf<String>()

    /** The record of the hang this run is in, or null. */
    private var openHang: NativeCrashRecord? = null

    /**
     * Whether the hang watch runs: [tick] is due every
     * [HangWatch.TICK_INTERVAL_MS] while it does.
     */
    val isWatching: Boolean get() = foreground && recording?.hangs == true

    /**
     * At the first plugin registration in this process. Sets the process
     * state summary; when capture is enabled, counts this run as unconfirmed,
     * records it, installs the JVM handler, reads new exits and settles the
     * hangs of earlier runs — unless
     * [MAX_UNCONFIRMED_RUNS] runs in a row never called `start`: then this
     * run stays dormant. Returns how many records it added.
     */
    fun register(): Int {
        try {
            platform.setProcessStateSummary(runId)
        } catch (_: Exception) {
            // Without the summary, exits of this run are not linked to it.
        }
        return store.locked {
            val state = store.readState()
            if (!state.enabled) return@locked 0
            if (state.unconfirmedRuns >= MAX_UNCONFIRMED_RUNS) {
                stayDormant()
                return@locked 0
            }
            val counted = state.copy(unconfirmedRuns = state.unconfirmedRuns + 1)
            store.writeState(counted)
            store.removeTemporaryFiles()
            store.trim()
            activate(counted)
            catchUp(counted)
        }
    }

    /** The result of [start]: the channel reply and how many records it added. */
    class Started(val reply: Map<String, Any>, val added: Int)

    /**
     * Enables capture with these options, resets the unconfirmed-run count,
     * initializes the exit watermark to now on the first enable, records this
     * run — a dormant one too — installs the JVM handler, reads new exits and
     * settles the hangs of earlier runs. Switching strict on strips the message from every record already in
     * the inbox; without [hangs] the hang watch stops. Until its [stop], the
     * engine [engineId] is one the watch runs for.
     */
    fun start(engineId: String, strict: Boolean, hangs: Boolean, diskWrites: Boolean): Started = store.locked {
        engines += engineId
        val previous = store.readState()
        // Before the state is written, so a strip cut short is redone by the next start.
        if (strict && !(previous.enabled && previous.strict)) store.stripMessages()
        val watermark = previous.exitWatermarkMs.takeIf { previous.enabled } ?: platform.nowMs()
        val state = CaptureState(
            enabled = true,
            strict = strict,
            hangs = hangs,
            diskWrites = diskWrites,
            unconfirmedRuns = 0,
            exitWatermarkMs = watermark,
        )
        store.writeState(state)
        activate(state)
        if (!hangs) stopWatch()
        val added = catchUp(state)
        Started(mapOf("runId" to runId, "directory" to store.directory.absolutePath), added)
    }

    /** Up to [max] records, claimed, as channel maps (no claim state). */
    fun claim(max: Int): List<Map<String, Any>> = store.locked {
        store.claim(max.coerceIn(0, InboxStore.MAX_RECORDS)).map { it.toJson() }
    }

    fun settle(recordId: String, delivered: Boolean) = store.locked { store.settle(recordId, delivered) }

    /**
     * The engine [engineId] closed its client, as told on the main thread at
     * [atMs]. After the last one the hang watch stops until a [start], and an
     * open hang ends as lived through; what the system or the JVM handler
     * reports is still recorded. Returns how many records it added.
     */
    fun stop(engineId: String, atMs: Long): Int {
        engines -= engineId
        if (engines.isNotEmpty()) return 0
        recording = recording?.let { Recording(it.strict, hangs = false, it.normalizer) }
        return endHang(hangWatch.stop(atMs))
    }

    /** Deletes `v1/`, writes the disabled state and stops recording. */
    fun disable() = store.locked {
        recording = null
        stopWatch()
        store.purge()
    }

    /**
     * The JVM handler's step, on the crashing thread: one bounded record,
     * written synchronously while capture is enabled. It may throw; the
     * handler guards it and chains either way.
     */
    fun recordUncaught(thread: Thread, error: Throwable) {
        val options = recording ?: return
        val record = options.normalizer.jvmCrash(error, options.strict, run, platform.nowMs())
        store.lockedOrNot(UNCAUGHT_LOCK_TIMEOUT_MS) { store.add(record) }
    }

    /**
     * The app came to the foreground or left it, as told on the main thread
     * at [atMs]. Returns how many records it added: leaving ends an open hang.
     */
    fun setForeground(foreground: Boolean, atMs: Long): Int {
        this.foreground = foreground
        return if (foreground) 0 else endHang(hangWatch.stop(atMs))
    }

    /** One tick of the hang watch; nothing unless it [isWatching]. */
    fun tick() {
        if (!isWatching) return
        val wallMs = platform.nowMs()
        val tick = hangWatch.tick(platform.elapsedMs(), wallMs)
        tick.ping?.let(platform::pingMainThread)
        val hang = tick.hang?.let(::recordOf)
        store.locked {
            if (tick.alive) quietly { store.writeAlive(runId, wallMs) }
            if (hang != null) quietly { store.writeHang(runId, OpenHangFile(hang, tick.hang.reportable)) }
        }
    }

    /** The main thread answered [ping] at [atMs]. Returns how many records that added. */
    fun answered(ping: Int, atMs: Long): Int = endHang(hangWatch.answered(ping, atMs))

    /** [hang] as its record, with the stack the main thread had when it was found. */
    private fun recordOf(hang: HangWatch.OpenHang): NativeCrashRecord {
        val known = openHang.takeUnless { hang.discovered }
        val record = known?.copy(durationMs = hang.durationMs)
            ?: normalizer.watchedHang(hang.startedAtMs, hang.durationMs, platform.mainThreadStack(), run)
        openHang = record
        return record
    }

    /**
     * The app lived through its open hang: the hang is a record now, or
     * nothing. The file holds the final record until the inbox has it, so an
     * app killed in between reports it at its next start, as the same record.
     */
    private fun endHang(ended: HangWatch.EndedHang?): Int {
        val hang = openHang ?: return 0
        if (ended == null) return 0
        openHang = null
        return store.locked {
            var added = 0
            if (ended.reported) {
                val record = hang.copy(durationMs = ended.durationMs)
                quietly { store.writeHang(runId, OpenHangFile(record, reportable = true)) }
                if (store.add(record)) added++
            }
            store.deleteHang(runId)
            added
        }
    }

    /** The watch stops and what it was measuring is dropped. */
    private fun stopWatch() {
        hangWatch.stop(platform.elapsedMs())
        openHang = null
        store.deleteHang(runId)
    }

    /**
     * Runs [write]; a file that cannot be written costs only itself, and what
     * it was to hold is written again: at the next tick, or the next start.
     */
    private inline fun quietly(write: () -> Unit) {
        try {
            write()
        } catch (_: IOException) {
            // A full disk, most likely.
        }
    }

    /**
     * A registration after [MAX_UNCONFIRMED_RUNS] runs without a `start` —
     * the host dropped native capture, or the app dies before Dart starts:
     * this run records nothing. Records still in the inbox — a crash-on-launch
     * loop's — wait for a fixed build's `start` until they expire; once none
     * is left, everything is purged.
     */
    private fun stayDormant() {
        store.removeTemporaryFiles()
        store.trim()
        if (store.stored().isEmpty()) store.purge()
    }

    /**
     * Starts recording: the run's `run.json` and the JVM handler. Each step
     * that fails costs only itself — a run without `run.json` its route and
     * trail, a missing handler its JVM records — so `start` still replies once
     * `state.json` is written.
     */
    private fun activate(state: CaptureState) {
        recording = Recording(strict = state.strict, hangs = state.hangs, normalizer = normalizer)
        try {
            if (!store.hasRun(runId)) store.writeRun(run)
        } catch (_: IOException) {
            // A report that names the run is matched to no other. A JVM crash
            // and a hang still say which build they are of; an exit does not,
            // and is dropped.
        }
        try {
            platform.installUncaughtExceptionHandler(::recordUncaught)
        } catch (_: Exception) {
            // Without the handler, JVM crashes arrive as REASON_CRASH exits.
        }
    }

    /**
     * Reads the new exits, settles the hangs of earlier runs and then drops
     * the runs over the ledger's cap. Returns how many records it added.
     *
     * An exit read that fails costs only this read: the watermark has not
     * moved, so the same exits are read again next time, and records already
     * added are refused by id. The hangs wait for that too, since one of those
     * exits may be how a run in a hang ended.
     */
    private fun catchUp(state: CaptureState): Int {
        val exits = try {
            readExits(state)
        } catch (_: Exception) {
            null
        }
        val hangs = settleHangs(exitsRead = exits != null, reported = state.hangs)
        store.pruneRuns(runId)
        return (exits ?: 0) + hangs
    }

    /**
     * Decides whose the open hang of each earlier run is: the fatal report of
     * that run, or its own when the system has none and hangs are [reported].
     * One that cannot be written keeps its file for the next time, and does not
     * hold up the others. Returns how many records it added.
     */
    private fun settleHangs(exitsRead: Boolean, reported: Boolean): Int {
        val hung = store.runs()
            .filter { it.runId != runId }
            .mapNotNull { run -> store.readHang(run.runId)?.let { run to it } }
        val runs = hung.map { (run) -> run }
        var added = 0
        for ((run, hang) in hung) {
            quietly { if (settleHang(run, hang, runs, exitsRead, reported)) added++ }
        }
        return added
    }

    /** Settles the open [hang] of [run], one of the [hung]; true when it became a record. */
    private fun settleHang(
        run: RunRecord,
        hang: OpenHangFile,
        hung: List<RunRecord>,
        exitsRead: Boolean,
        reported: Boolean,
    ): Boolean {
        val inbox = store.stored().sortedWith(InboxStore.oldestFirst)
        // Recorded, or given to its crash, before the app was killed with the
        // file still there.
        val settled = inbox.any {
            it.recordId == hang.record.recordId ||
                it.record.runId == run.runId &&
                it.record.mainThreadHang?.startedAtMs == hang.record.occurredAtMs
        } || hang.record.recordId in store.readSeen().ids
        var added = false
        if (!settled) {
            val crash = inbox.firstOrNull {
                it.record.kind.isFatal && it.claimedUntilMs == null && it.record.mainThreadHang == null &&
                    hungRunOf(it.record, hung) == run.runId
            }
            if (crash != null) {
                hangAtCrash(hang.record, crash.record)?.let { store.giveHang(crash, it) }
            } else if (!exitsRead) {
                return false
            } else {
                added = hang.reportable && reported && store.add(hang.record)
            }
        }
        store.deleteHang(run.runId)
        return added
    }

    /**
     * [hang] as it was when the run [crash]ed; null when it was none yet. The
     * system keeps a process alive after an uncaught exception, for as long as
     * its dialog is open, and a main thread that died answers nobody meanwhile.
     * Every other fatal report is dated when the process was gone.
     */
    private fun hangAtCrash(hang: NativeCrashRecord, crash: NativeCrashRecord): NativeCrashRecord? {
        if (crash.source != RecordSource.JVM) return hang
        val lastedMs = minOf(hang.durationMs ?: 0, crash.occurredAtMs - hang.occurredAtMs)
        return if (lastedMs < HangWatch.THRESHOLD_MS) null else hang.copy(durationMs = lastedMs)
    }

    /** The one of the [hung] runs [crash] is the end of: the run it names, else its process. */
    private fun hungRunOf(crash: NativeCrashRecord, hung: List<RunRecord>): String? = crash.runId
        ?: hung.lastOrNull { it.pid == crash.pid && it.startedAtMs <= crash.occurredAtMs }?.runId

    /** Reads the exits newer than the watermark, adds their records, moves the watermark. */
    private fun readExits(state: CaptureState): Int {
        val watermark = state.exitWatermarkMs ?: return 0
        val reports = platform.historicalExits()
        if (reports.isEmpty()) return 0
        val jvmCrashes = store.stored().mapNotNull { JvmCrash.of(it.record) } + store.readSeen().jvmCrashes
        val result = ExitCollector.collect(reports, watermark, jvmCrashes, normalizer, state.strict)
        val added = result.records.count { store.add(it) }
        if (result.watermarkMs > watermark) store.writeState(state.copy(exitWatermarkMs = result.watermarkMs))
        return added
    }

    companion object {
        /** Registrations in a row without a `start` after which a run stays dormant. */
        const val MAX_UNCONFIRMED_RUNS = 3

        private const val UNCAUGHT_LOCK_TIMEOUT_MS = 250L
    }
}
