package dev.codexpocket.app

import android.app.Application
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import dev.codexpocket.app.data.PocketRepository
import dev.codexpocket.app.data.ExecutionLocations
import dev.codexpocket.app.data.StashService
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

class PocketApplication : Application(), DefaultLifecycleObserver {
    internal val locations by lazy { ExecutionLocations(this) }
    // The home-screen widget shows the notes, so it is redrawn when they change, whether or not a page is open.
    internal val stash by lazy { StashService(this) { locations }.also { service ->
        kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.Default).launch {
            service.store.loaded.first { it }
            service.store.notes.collect { notes ->
                StashInboxWidgetProvider.refresh(this@PocketApplication, notes)
                // The notes say when each to-do is to be brought up; the alarm follows them.
                runCatching { StashReminders.sync(this@PocketApplication, notes) }
            }
        }
    } }
    /** Looks for a newer version among the published releases; asked from Settings, and quietly once a day. */
    internal val updater by lazy { dev.codexpocket.app.data.AppUpdater(this, BuildConfig.VERSION_NAME) }
    val repository get() = checkNotNull(locations.active.value) { "Execution locations are initializing" }
    override fun onCreate() {
        super<Application>.onCreate(); ProcessLifecycleOwner.get().lifecycle.addObserver(this)
        // A debug build says how long each request to the computer took: where a slow page spends its time.
        if (applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0)
            dev.codexpocket.wire.requestObserver = { method, millis, failure ->
                android.util.Log.d("PocketRpc", "method=$method ms=$millis${failure?.let { " failure=$it" }.orEmpty()}")
            }
        Thread { StashCaptureActivity.publishShortcut(this) }.start()
    }
    override fun onStart(owner: LifecycleOwner) {
        locations.setForeground(true)
        // Tests drive the app without the network; nothing is looked up by itself there.
        if (runCatching { Class.forName("androidx.test.platform.app.InstrumentationRegistry") }.isFailure) runCatching { updater.checkQuietly() }
    }
    override fun onStop(owner: LifecycleOwner) = locations.setForeground(false)
}
