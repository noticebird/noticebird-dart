package dev.noticebird.nativecrashes

import android.annotation.SuppressLint
import android.app.Application
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import dev.noticebird.nativecrashes.core.CaptureCore
import dev.noticebird.nativecrashes.core.HangWatch
import dev.noticebird.nativecrashes.core.RecordRules
import dev.noticebird.nativecrashes.core.toHex
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.SecureRandom
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** Which engine's capture a `start` or a `stop` is of. */
internal val MethodCall.engineId: String
    get() = (arguments as? Map<*, *>)?.get("engineId") as? String ?: ""

/**
 * The one collector of this process, shared by every engine that registers
 * the plugin (a headless engine registers it again). The first registration
 * creates the run; every channel call and every tick of the hang watch runs on
 * one serial thread, and every reply and arrival goes back on the main thread.
 * Nothing here throws into the host: each entry point catches [Throwable], and
 * a failure replies with an empty result.
 *
 * It holds only the application context, which lives as long as the process.
 */
@SuppressLint("StaticFieldLeak")
internal object ProcessCollector {
    private const val DIRECTORY = "noticebird_native/v1"

    private val registered = AtomicBoolean(false)
    private val executor: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { task ->
        Thread(task, "noticebird_native").apply { isDaemon = true }
    }
    private val main by lazy { Handler(Looper.getMainLooper()) }

    /**
     * The application context — a process singleton, so holding it here leaks
     * nothing. Written at registration, read on the executor.
     */
    @Volatile
    private var context: Context? = null

    /** Executor thread only. */
    private var core: CaptureCore? = null

    /** Whether the hang watch's next tick is set. Executor thread only. */
    private var ticking = false

    /** Main thread only: one sink per listening engine. */
    private val sinks = LinkedHashSet<EventChannel.EventSink>()

    /**
     * At every engine's registration; only the first one registers the run.
     * The context is kept before that, so a call from any engine finds it.
     */
    fun attach(context: Context) {
        if (this.context == null) this.context = context.applicationContext ?: context
        if (!registered.compareAndSet(false, true)) return
        execute { ensureCore() }
        (this.context as? Application)?.registerActivityLifecycleCallbacks(ForegroundObserver(::setForeground))
    }

    fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "start" -> reply(result, fallback = emptyMap<String, Any>()) {
                val arguments = call.arguments as? Map<*, *>
                val started = ensureCore()?.start(
                    engineId = call.engineId,
                    strict = arguments?.get("strict") == true,
                    hangs = arguments?.get("hangs") == true,
                    diskWrites = arguments?.get("diskWrites") == true,
                ) ?: return@reply emptyMap<String, Any>()
                emit(started.added)
                started.reply
            }
            "claim" -> reply(result, fallback = emptyList<Any>()) {
                val max = ((call.arguments as? Map<*, *>)?.get("max") as? Number)?.toLong() ?: 0L
                ensureCore()?.claim(max.coerceIn(0L, Int.MAX_VALUE.toLong()).toInt()) ?: emptyList<Any>()
            }
            "settle" -> reply(result, fallback = null) {
                val arguments = call.arguments as? Map<*, *>
                val recordId = arguments?.get("recordId") as? String
                val delivered = arguments?.get("delivered") as? Boolean
                if (recordId != null && delivered != null && RecordRules.RECORD_ID.matches(recordId)) {
                    ensureCore()?.settle(recordId, delivered)
                }
                null
            }
            "stop" -> {
                stop(call.engineId)
                reply(result, fallback = null) { null }
            }
            "disable" -> reply(result, fallback = null) {
                ensureCore()?.disable()
                null
            }
            else -> result.notImplemented()
        }
    }

    /**
     * The engine [engineId] closed its client, or is gone. On the main thread,
     * whose answer to the hang watch this is too.
     */
    fun stop(engineId: String) {
        val atMs = SystemClock.uptimeMillis()
        execute { emit(ensureCore()?.stop(engineId, atMs) ?: 0) }
    }

    fun addSink(sink: EventChannel.EventSink) {
        sinks.add(sink)
    }

    fun removeSink(sink: EventChannel.EventSink) {
        sinks.remove(sink)
    }

    /** The core, created and registered at the first need. Executor thread only. */
    private fun ensureCore(): CaptureCore? {
        core?.let { return it }
        val context = context ?: return null
        val created = CaptureCore(
            directory = File(context.noBackupFilesDir, DIRECTORY),
            platform = AndroidCapturePlatform(context) { ping, atMs ->
                execute { emit(core?.answered(ping, atMs) ?: 0) }
            },
            runId = newRunId(),
        )
        core = created
        try {
            emit(created.register())
        } catch (_: Throwable) {
            // A failed registration leaves the run unrecorded; `start` still
            // enables capture.
        }
        return created
    }

    /** On the main thread, whose answer to the hang watch this is too. */
    private fun setForeground(foreground: Boolean) {
        val atMs = SystemClock.uptimeMillis()
        execute { emit(ensureCore()?.setForeground(foreground, atMs) ?: 0) }
    }

    /** Sets the hang watch's next tick while it runs. Executor thread only. */
    private fun keepTicking() {
        if (ticking || core?.isWatching != true) return
        ticking = true
        executor.schedule(
            {
                ticking = false
                guarded { core?.tick() }
            },
            HangWatch.TICK_INTERVAL_MS,
            TimeUnit.MILLISECONDS,
        )
    }

    /** Runs [work] on the executor and replies its value, or [fallback], on the main thread. */
    private fun reply(result: MethodChannel.Result, fallback: Any?, work: () -> Any?) {
        val submitted = execute {
            val value = try {
                work()
            } catch (_: Throwable) {
                fallback
            }
            onMain { result.success(value) }
        }
        if (!submitted) onMain { result.success(fallback) }
    }

    /** Tells every listening engine that [count] records arrived. */
    private fun emit(count: Int) {
        if (count <= 0) return
        onMain {
            for (sink in sinks.toList()) {
                try {
                    sink.success(count)
                } catch (_: Throwable) {
                    // A sink of a detached engine: nothing to tell.
                }
            }
        }
    }

    private fun execute(work: () -> Unit): Boolean = try {
        executor.execute { guarded(work) }
        true
    } catch (_: Throwable) {
        false
    }

    /**
     * One task of the executor: [work], and then the hang watch's next tick,
     * since any task may have started the watch.
     */
    private fun guarded(work: () -> Unit) {
        try {
            work()
        } catch (_: Throwable) {
            // Reporting must never affect the host application.
        }
        keepTicking()
    }

    private fun onMain(work: () -> Unit) {
        try {
            main.post {
                try {
                    work()
                } catch (_: Throwable) {
                    // Reporting must never affect the host application.
                }
            }
        } catch (_: Throwable) {
            // No main looper to post to: nothing to reply on.
        }
    }

    private fun newRunId(): String = ByteArray(16).also { SecureRandom().nextBytes(it) }.toHex()
}
