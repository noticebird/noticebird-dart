package dev.noticebird.nativecrashes

import android.app.Activity
import android.app.Application
import android.os.Bundle

/**
 * Tells [onChange], on the main thread, when the app comes to the foreground
 * (an activity starts) and when it leaves it (none is started any more).
 *
 * An activity that started before this was registered counts from its next
 * start. The process's importance could tell of it, but is that of the
 * foreground too while a broadcast wakes the app without one.
 */
internal class ForegroundObserver(
    private val onChange: (foreground: Boolean) -> Unit,
) : Application.ActivityLifecycleCallbacks {
    private val started = HashSet<Activity>()

    override fun onActivityStarted(activity: Activity) {
        started.add(activity)
        onChange(true)
    }

    override fun onActivityStopped(activity: Activity) {
        started.remove(activity)
        if (started.isEmpty()) onChange(false)
    }

    override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit

    override fun onActivityResumed(activity: Activity) = Unit

    override fun onActivityPaused(activity: Activity) = Unit

    override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit

    override fun onActivityDestroyed(activity: Activity) = Unit
}
