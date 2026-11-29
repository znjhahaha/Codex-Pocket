package dev.codexpocket.app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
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
                })
            } }
        }
    }

    private data class SharedContent(val text: String, val uris: List<Uri>)

    @Suppress("DEPRECATION")
    private fun sharedContent(intent: Intent?): SharedContent {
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
        fun intent(context: Context) = Intent(context, StashCaptureActivity::class.java)
            .setAction(ACTION).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_MULTIPLE_TASK)
        const val ACTION = "dev.codexpocket.app.STASH_CAPTURE"

        /** The launcher's long-press entry. Dynamic, so every build variant points at its own package. */
        fun publishShortcut(context: Context) {
            runCatching {
                ShortcutManagerCompat.pushDynamicShortcut(context, ShortcutInfoCompat.Builder(context, "stash_capture")
                    .setShortLabel("记一条").setLongLabel("记一条灵感")
                    .setIcon(IconCompat.createWithResource(context, R.drawable.ic_stash_shortcut))
                    .setIntent(intent(context)).build())
            }
        }
    }
}

class StashTileService : TileService() {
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
