package dev.codexpocket.app

import android.app.Application
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import dev.codexpocket.app.data.PocketRepository
import dev.codexpocket.app.data.ExecutionLocations
import dev.codexpocket.app.data.StashService
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

class PocketApplication : Application(), DefaultLifecycleObserver {
    internal val locations by lazy { ExecutionLocations(this).also(::watchShortcuts) }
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
    // The language the app speaks is read before anything is shown or said in a notification.
    override fun attachBaseContext(base: android.content.Context) { PocketLanguage.start(base); super.attachBaseContext(PocketLanguage.localized(base)) }
    override fun onCreate() {
        super<Application>.onCreate(); ProcessLifecycleOwner.get().lifecycle.addObserver(this)
        // A debug build says how long each request to the computer took: where a slow page spends its time.
        if (applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0)
            dev.codexpocket.wire.requestObserver = { method, millis, failure ->
                android.util.Log.d("PocketRpc", "method=$method ms=$millis${failure?.let { " failure=$it" }.orEmpty()}")
            }
        Thread { StashCaptureActivity.publishShortcut(this) }.start()
    }

    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    private fun watchShortcuts(locations: ExecutionLocations) {
        // The launcher's long-press menu follows the conversations worked in last. Only the list of conversations
        // is watched (a reply being written changes the state many times a second), and a burst of changes is one update.
        kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.Default).launch {
            locations.active.filterNotNull().flatMapLatest { it.state }.map { it.chats to it.computerId }.distinctUntilChanged()
                .collectLatest { (chats, computer) ->
                    kotlinx.coroutines.delay(1500)
                    ConversationShortcuts.publish(this@PocketApplication, ConversationShortcuts.pick(dev.codexpocket.app.data.PocketState(chats = chats, computerId = computer)))
                }
        }
    }
    override fun onStart(owner: LifecycleOwner) {
        locations.setForeground(true)
        // Tests drive the app without the network; nothing is looked up by itself there.
        if (runCatching { Class.forName("androidx.test.platform.app.InstrumentationRegistry") }.isFailure) runCatching { updater.checkQuietly() }
    }
    override fun onStop(owner: LifecycleOwner) = locations.setForeground(false)
}
