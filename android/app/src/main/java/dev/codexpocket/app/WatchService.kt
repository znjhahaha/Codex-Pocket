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
import dev.codexpocket.app.ui.*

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
        fun watchNotification(words: WatchWords, task: TaskRow? = null) = NotificationCompat.Builder(this, "watch")
            .setSmallIcon(R.drawable.ic_pocket_notification).setContentTitle(words.title).setContentText(words.body)
            .setContentIntent(open).setOngoing(true).setOnlyAlertOnce(true).setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setPublicVersion(privateVersion("watch"))
            .apply {
                val chat = task?.chat
                if (task != null && chat != null) {
                    val target = PendingIntent.getActivity(this@WatchService, chat.key.encoded.hashCode(),
                        Intent(this@WatchService, MainActivity::class.java).putExtra("pocketChat", chat.key.encoded),
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                    setContentIntent(target)
                    setContentTitle("Pocket · " + projectName(task.cwd))
                    setContentText(tr(task.action.ifBlank { task.lane.title }) + " · " + words.body)
                    setLargeIcon(liveFace(task.lane))
                    if (task.total > 0) setProgress(task.total, task.done, false)
                    addAction(0, tr(if (task.lane == Lane.Pending) "需要你处理" else "查看进度"), target)
                }
            }.addAction(0, words.stop, stop).build()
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
                    var said: Pair<WatchWords, TaskRow?>? = null
                    while (isActive) {
                        val state = current.state.value
                        val text = watchWords(this@WatchService, state)
                        val task = if (!state.online) null else taskRows(state, current.projects.tasks.value.values, current::taskTimeline)
                            .firstOrNull { it.chat != null && it.lane in setOf(Lane.Pending, Lane.Active, Lane.Review) }
                        if (said != (text to task)) {
                            said = text to task
                            if (manager.areNotificationsEnabled()) manager.notify(101, watchNotification(text, task))
                        }
                        delay(1000)
                    }
                }
                current.conversationAlerts.collect { alert ->
                    val id = (alert.key.encoded + alert.kind).hashCode()
                    val target = PendingIntent.getActivity(this@WatchService, id, Intent(this@WatchService, MainActivity::class.java).putExtra("pocketChat", alert.key.encoded), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                    if (manager.areNotificationsEnabled()) manager.notify(id, NotificationCompat.Builder(this@WatchService, "activity").setSmallIcon(R.drawable.ic_pocket_notification).setContentTitle(alert.title).setContentText(PocketLanguage.localized(this@WatchService).getString(R.string.notification_review)).setContentIntent(target).setAutoCancel(true).setVisibility(NotificationCompat.VISIBILITY_PRIVATE).setPublicVersion(privateVersion("activity")).build())
                }
            } }
        }
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int { if (intent?.action == "stop") stopSelf(); return START_NOT_STICKY }
    override fun onDestroy() { repository?.setWatch(false); scope.cancel(); stopForeground(STOP_FOREGROUND_REMOVE); super.onDestroy() }
    private fun privateVersion(channel: String) = NotificationCompat.Builder(this, channel)
        .setSmallIcon(R.drawable.ic_pocket_notification).setContentTitle("Pocket")
        .setContentText(getString(R.string.notification_review)).build()

    private fun liveFace(lane: Lane): android.graphics.Bitmap {
        val bitmap = android.graphics.Bitmap.createBitmap(96, 96, android.graphics.Bitmap.Config.ARGB_8888)
        val canvas = android.graphics.Canvas(bitmap)
        canvas.scale(4f, 4f)
        val ink = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
            style = android.graphics.Paint.Style.STROKE
            strokeCap = android.graphics.Paint.Cap.ROUND
            strokeWidth = 1.7f
            color = getColor(if (Build.VERSION.SDK_INT >= 31) android.R.color.system_accent1_600 else android.R.color.darker_gray)
        }
        canvas.drawPath(androidx.core.graphics.PathParser.createPathFromPathData(AssistantGlyphs.Head)!!, ink)
        for (x in listOf(9f, 15f)) when (lane) {
            Lane.Review -> canvas.drawArc(x-1.3f,10f,x+1.3f,13f,200f,140f,false,ink)
            Lane.Pending -> canvas.drawCircle(x,11f,1f,ink)
            else -> canvas.drawLine(x,10f,x,12f,ink)
        }
        return bitmap
    }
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
