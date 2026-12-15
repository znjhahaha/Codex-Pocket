package dev.codexpocket.app

import android.app.*
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import dev.codexpocket.app.data.PocketState
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.collectLatest
import dev.codexpocket.app.data.PocketRepository

class WatchService : Service() {
    override fun attachBaseContext(base: android.content.Context) = super.attachBaseContext(PocketLanguage.localized(base))
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var repository: PocketRepository? = null
    override fun onCreate() {
        super.onCreate()
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel("watch", getString(R.string.notification_channel_connection), NotificationManager.IMPORTANCE_LOW))
        manager.createNotificationChannel(NotificationChannel("activity", getString(R.string.notification_channel_activity), NotificationManager.IMPORTANCE_DEFAULT))
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val stop = PendingIntent.getService(this, 1, Intent(this, WatchService::class.java).setAction("stop"), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        fun watchNotification(words: WatchWords) = NotificationCompat.Builder(this, "watch")
            .setSmallIcon(R.drawable.ic_pocket_notification).setContentTitle(words.title).setContentText(words.body)
            .setContentIntent(open).setOngoing(true).setOnlyAlertOnce(true).setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .addAction(0, words.stop, stop).build()
        val notification = watchNotification(watchWords(this, null))
        if (Build.VERSION.SDK_INT >= 29) startForeground(101, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE) else startForeground(101, notification)
        scope.launch {
            // Watching follows the selected location; the one left behind stops being watched.
            (application as PocketApplication).locations.active.filterNotNull().collectLatest { current -> coroutineScope {
                repository?.takeIf { it !== current }?.setWatch(false)
                repository = current
                current.setWatch(true)
                // Looked at once a second rather than on every change: a reply being written changes the state many
                // times a second, and what this line says changes a few times an hour.
                launch {
                    var said: WatchWords? = null
                    while (isActive) {
                        val text = watchWords(this@WatchService, current.state.value)
                        if (text != said) { said = text; if (manager.areNotificationsEnabled()) manager.notify(101, watchNotification(text)) }
                        delay(1000)
                    }
                }
                current.conversationAlerts.collect { alert ->
                    val id = (alert.key.encoded + alert.kind).hashCode()
                    val target = PendingIntent.getActivity(this@WatchService, id, Intent(this@WatchService, MainActivity::class.java).putExtra("pocketChat", alert.key.encoded), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                    if (manager.areNotificationsEnabled()) manager.notify(id, NotificationCompat.Builder(this@WatchService, "activity").setSmallIcon(R.drawable.ic_pocket_notification).setContentTitle(alert.title).setContentText(PocketLanguage.localized(this@WatchService).getString(R.string.notification_review)).setContentIntent(target).setAutoCancel(true).setVisibility(NotificationCompat.VISIBILITY_PRIVATE).build())
                }
            } }
        }
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int { if (intent?.action == "stop") stopSelf(); return START_NOT_STICKY }
    override fun onDestroy() { repository?.setWatch(false); scope.cancel(); stopForeground(STOP_FOREGROUND_REMOVE); super.onDestroy() }
    override fun onBind(intent: Intent?): IBinder? = null
}

/**
 * What the standing notification says: the connection and, while connected, what the conversations are doing, so a
 * glance at the shade answers "is it still working" and "is it waiting for me" without opening the app.
 */
internal data class WatchWords(val title: String, val body: String, val stop: String)

internal fun watchWords(context: android.content.Context, state: PocketState?): WatchWords {
    val words = PocketLanguage.localized(context)
    return WatchWords(words.getString(R.string.notification_watch_title),
        state?.let { watchStatusText(words, it) } ?: words.getString(R.string.delivery_watch_connecting),
        words.getString(R.string.notification_watch_stop))
}

internal fun watchStatusText(context: android.content.Context, state: PocketState): String {
    val connection = PocketLanguage.localized(context).getString(watchStatusResource(state))
    if (!state.online) return connection
    val statuses = state.chats.filter { !it.archived }.map { dev.codexpocket.app.ui.homeChatStatus(state, it) }
    val running = statuses.count { it == "inProgress" }
    val waiting = statuses.count { it == "pending" }
    return tr(listOfNotNull(connection, "$running 个会话运行中".takeIf { running > 0 }, "$waiting 个等待你确认".takeIf { waiting > 0 }).joinToString(" · "))
}

internal fun watchStatusResource(state: PocketState): Int = when {
    !state.paired -> R.string.delivery_watch_unpaired
    state.online && state.runtimes.none { it.online } -> R.string.delivery_watch_no_runtime
    state.online -> R.string.delivery_watch_connected
    state.connection.equals("Connecting", ignoreCase = true) -> R.string.delivery_watch_connecting
    state.connection.equals("Reconnecting", ignoreCase = true) -> R.string.delivery_watch_reconnecting
    else -> R.string.delivery_watch_offline
}
