package dev.codexpocket.app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.service.quicksettings.TileService
import android.widget.RemoteViews
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import dev.codexpocket.app.ui.PocketTheme
import dev.codexpocket.app.ui.PocketOverlayHost
import dev.codexpocket.app.ui.StashCaptureSheet

/** A blank note that is ready to type into: from the tile, the widget, the launcher shortcut or another app's share. */
class StashCaptureActivity : ComponentActivity() {
    override fun attachBaseContext(base: android.content.Context) = super.attachBaseContext(PocketLanguage.localized(base))
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val stash = (application as PocketApplication).stash
        // The sheet restores its edits and import cursor; the original share remains available
        // if Android recreates the activity before all attachments have been imported.
        val shared = sharedContent(intent)
        val theme = getSharedPreferences("settings", MODE_PRIVATE).getString("theme", "system") ?: "system"
        setContent {
            PocketTheme(theme) { PocketOverlayHost {
                StashCaptureSheet(stash, shared.text, shared.uris, onDone = ::finish, onOpenFull = { id ->
                    startActivity(Intent(this, MainActivity::class.java).putExtra(MainActivity.OPEN_STASH, id)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP))
                    finish()
                }, startAsTodo = intent?.getBooleanExtra(TODO, false) == true)
            } }
        }
    }

    private data class SharedContent(val text: String, val uris: List<Uri>)

    @Suppress("DEPRECATION")
    private fun sharedContent(intent: Intent?): SharedContent {
        // Text selected in another app arrives as the selection itself.
        if (intent?.action == Intent.ACTION_PROCESS_TEXT)
            return SharedContent(intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString().orEmpty().take(200_000), emptyList())
        if (intent?.action !in setOf(Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE)) return SharedContent("", emptyList())
        val subject = intent?.getStringExtra(Intent.EXTRA_SUBJECT).orEmpty()
        val text = intent?.getStringExtra(Intent.EXTRA_TEXT).orEmpty().take(200_000)
        val uris = when (intent?.action) {
            Intent.ACTION_SEND -> listOfNotNull(if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java) else intent.getParcelableExtra(Intent.EXTRA_STREAM))
            else -> (if (Build.VERSION.SDK_INT >= 33) intent?.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java) else intent?.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)).orEmpty()
        }.filter { it.scheme == "content" }.take(8)
        return SharedContent(listOf(subject, text).filter(String::isNotBlank).distinct().joinToString("\n\n"), uris)
    }

    companion object {
        /** [todo] opens the sheet ready to write to-dos. */
        fun intent(context: Context, todo: Boolean = false) = Intent(context, StashCaptureActivity::class.java)
            .setAction(ACTION).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_MULTIPLE_TASK).putExtra(TODO, todo)
        const val ACTION = "dev.codexpocket.app.STASH_CAPTURE"
        const val TODO = "dev.codexpocket.app.STASH_TODO"

        /** The launcher's long-press entry. Dynamic, so every build variant points at its own package. */
        fun publishShortcut(context: Context) {
            runCatching {
                ShortcutManagerCompat.pushDynamicShortcut(context, ShortcutInfoCompat.Builder(context, "stash_capture")
                    .setShortLabel(tr("记一条")).setLongLabel(tr("记一条灵感"))
                    .setIcon(IconCompat.createWithResource(context, R.drawable.ic_stash_shortcut))
                    .setIntent(intent(context)).build())
            }
        }
    }
}

class StashTileService : TileService() {
    override fun attachBaseContext(base: android.content.Context) = super.attachBaseContext(PocketLanguage.localized(base))
    // The Intent overload is required below API 34; newer devices use PendingIntent.
    @android.annotation.SuppressLint("StartActivityAndCollapseDeprecated")
    @Suppress("DEPRECATION")
    override fun onClick() {
        super.onClick()
        val intent = StashCaptureActivity.intent(this)
        if (Build.VERSION.SDK_INT >= 34) startActivityAndCollapse(PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
        else startActivityAndCollapse(intent)
    }
}

class StashWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val open = PendingIntent.getActivity(context, 0, StashCaptureActivity.intent(context), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        ids.forEach { id ->
            manager.updateAppWidget(id, RemoteViews(context.packageName, R.layout.widget_stash).apply { setOnClickPendingIntent(R.id.stash_widget, open) })
        }
    }
}

/**
 * The notes on the home screen: the line a thought is written into, and under it the latest ones still open. A tap on
 * the line opens the quick capture; a tap on a note opens it in Pocket. Redrawn whenever the notes change.
 */
class StashInboxWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val stash = (context.applicationContext as? PocketApplication)?.stash
        render(context, manager, ids, stash?.store?.notes?.value.orEmpty(), stash?.store?.loaded?.value == true)
    }

    companion object {
        private val lines = intArrayOf(R.id.stash_inbox_note1, R.id.stash_inbox_note2, R.id.stash_inbox_note3)

        fun canPin(context: Context) = runCatching { AppWidgetManager.getInstance(context).isRequestPinAppWidgetSupported }.getOrDefault(false)

        /** Asks the launcher to place the widget; the launcher shows its own confirmation. */
        fun pin(context: Context) = runCatching {
            AppWidgetManager.getInstance(context).requestPinAppWidget(ComponentName(context, StashInboxWidgetProvider::class.java), null, null)
        }.getOrDefault(false)

        internal fun refresh(context: Context, notes: List<dev.codexpocket.app.data.StashNote>) {
            runCatching {
                val manager = AppWidgetManager.getInstance(context)
                val ids = manager.getAppWidgetIds(ComponentName(context, StashInboxWidgetProvider::class.java))
                if (ids.isNotEmpty()) render(context, manager, ids, notes, true)
            }
        }

        /** The notes the widget shows: still open, pinned ones first, then the newest. */
        internal fun shown(notes: List<dev.codexpocket.app.data.StashNote>) = notes.filter { it.status != dev.codexpocket.app.data.StashStatus.Done && !it.blank }
            .sortedWith(compareByDescending<dev.codexpocket.app.data.StashNote> { it.pinned }.thenByDescending { it.id }).take(3)

        /** A note on the widget: a list of to-dos is shown as the next one still to be done. */
        internal fun label(note: dev.codexpocket.app.data.StashNote): String {
            val next = dev.codexpocket.app.data.StashText.tasks(note.body).firstOrNull { !it.done }
            return if (next != null && note.title.isBlank() && dev.codexpocket.app.data.StashText.onlyTasks(note.body)) "☐ ${next.text}" else note.displayTitle
        }

        private fun render(context: Context, manager: AppWidgetManager, ids: IntArray, notes: List<dev.codexpocket.app.data.StashNote>, loaded: Boolean) {
            val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            val capture = PendingIntent.getActivity(context, 1, StashCaptureActivity.intent(context), flags)
            // The request code keeps the to-do entry apart: extras alone do not make two intents different.
            val todo = PendingIntent.getActivity(context, 2, StashCaptureActivity.intent(context, todo = true), flags)
            val shown = shown(notes)
            ids.forEach { id ->
                val views = RemoteViews(context.packageName, R.layout.widget_stash_inbox)
                views.setOnClickPendingIntent(R.id.stash_inbox_capture, capture)
                views.setOnClickPendingIntent(R.id.stash_inbox, capture)
                views.setOnClickPendingIntent(R.id.stash_inbox_todo, todo)
                views.setViewVisibility(R.id.stash_inbox_empty, if (shown.isEmpty() && loaded) android.view.View.VISIBLE else android.view.View.GONE)
                lines.forEachIndexed { index, line ->
                    val note = shown.getOrNull(index)
                    views.setViewVisibility(line, if (note == null) android.view.View.GONE else android.view.View.VISIBLE)
                    if (note != null) {
                        views.setTextViewText(line, label(note))
                        // The request code is the note's number, so each line keeps its own intent.
                        views.setOnClickPendingIntent(line, PendingIntent.getActivity(context, 100 + note.id, Intent(context, MainActivity::class.java)
                            .putExtra(MainActivity.OPEN_STASH, note.id).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP), flags))
                    }
                }
                manager.updateAppWidget(id, views)
            }
        }
    }
}
