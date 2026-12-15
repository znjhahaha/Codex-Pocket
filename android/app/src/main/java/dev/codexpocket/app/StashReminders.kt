package dev.codexpocket.app

import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import dev.codexpocket.app.data.StashNote
import dev.codexpocket.app.data.StashRemind
import dev.codexpocket.app.data.StashReminder
import dev.codexpocket.app.data.settle
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Brings to-dos and notes up at the time they were given. One alarm is kept for the next of them; when it goes off
 * everything that has come due is shown once and the alarm is set for the one after. The notes are the only record:
 * reading them again (after a restart, a change of clock, an update) sets the same alarm.
 */
internal object StashReminders {
    const val CHANNEL = "stash-reminders"
    const val ACTION_DUE = "dev.codexpocket.app.STASH_REMIND_DUE"
    const val ACTION_DONE = "dev.codexpocket.app.STASH_REMIND_DONE"
    const val ACTION_LATER = "dev.codexpocket.app.STASH_REMIND_LATER"
    const val NOTE = "note"; const val LINE = "line"; const val TEXT = "text"; const val ID = "id"
    private const val PREFS = "stash-reminders"
    private const val SHOWN = "shown"
    /** A reminder that came due while the phone was off is still shown when it is found within this long. */
    private const val STALE = 12L * 60 * 60 * 1000
    private const val REMEMBERED = 7L * 24 * 60 * 60 * 1000

    fun sync(context: Context, notes: List<StashNote>, now: Long = System.currentTimeMillis()) {
        val all = StashRemind.all(notes)
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val shown = prefs.getStringSet(SHOWN, emptySet()).orEmpty()
        val due = all.filter { it.at <= now && it.key !in shown }
        due.filter { now - it.at <= STALE }.forEach { show(context, it) }
        // What was shown is remembered for a while even after its to-do is ticked, so unticking it does not show it again.
        val kept = shown.filterTo(HashSet()) { key -> (key.substringAfterLast(':').toLongOrNull() ?: 0) > now - REMEMBERED } + due.map { it.key }
        if (kept != shown) prefs.edit().putStringSet(SHOWN, kept).apply()
        val alarm = context.getSystemService(AlarmManager::class.java) ?: return
        val wake = PendingIntent.getBroadcast(context, 0, Intent(context, StashReminderReceiver::class.java).setAction(ACTION_DUE),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val next = all.firstOrNull { it.at > now }
        if (next == null) { alarm.cancel(wake); return }
        // Exact where the system allows it without asking; otherwise within a few minutes, which is near enough.
        runCatching {
            if (Build.VERSION.SDK_INT < 31 || alarm.canScheduleExactAlarms()) alarm.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, next.at, wake)
            else alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, next.at, wake)
        }.onFailure { runCatching { alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, next.at, wake) } }
    }

    private fun show(context: Context, reminder: StashReminder) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.createNotificationChannel(NotificationChannel(CHANNEL, PocketLanguage.localized(context).getString(R.string.notification_channel_stash_reminders), NotificationManager.IMPORTANCE_HIGH))
        val id = reminder.key.hashCode()
        val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        val open = PendingIntent.getActivity(context, id, Intent(context, MainActivity::class.java).putExtra(MainActivity.OPEN_STASH, reminder.note)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP), flags)
        fun answer(action: String) = PendingIntent.getBroadcast(context, id, Intent(context, StashReminderReceiver::class.java).setAction(action)
            .putExtra(NOTE, reminder.note).putExtra(LINE, reminder.line ?: -1).putExtra(TEXT, reminder.text).putExtra(ID, id), flags)
        val notification = NotificationCompat.Builder(context, CHANNEL).setSmallIcon(R.drawable.ic_pocket_notification)
            .setContentTitle(reminder.text.take(80))
            .setContentText(tr(if (reminder.line == null) "灵感 #${reminder.note} 到时间了" else "待办到时间了 · 灵感 #${reminder.note}"))
            .setContentIntent(open).setAutoCancel(true).setCategory(NotificationCompat.CATEGORY_REMINDER).setPriority(NotificationCompat.PRIORITY_HIGH)
            .addAction(0, tr("完成"), answer(ACTION_DONE)).addAction(0, tr("一小时后"), answer(ACTION_LATER)).build()
        runCatching { manager.notify(id, notification) }
    }
}

/** The alarm going off, an answer given on a reminder, or a reason to set the alarm again (restart, clock, update). */
class StashReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext as? PocketApplication ?: return
        val pending = goAsync()
        CoroutineScope(SupervisorJob() + Dispatchers.Default).launch {
            try {
                val store = app.stash.store
                withTimeoutOrNull(8_000) { store.loaded.first { it } }
                val action = intent.action
                if (action == StashReminders.ACTION_DONE || action == StashReminders.ACTION_LATER) {
                    val line = intent.getIntExtra(StashReminders.LINE, -1).takeIf { it >= 0 }
                    val text = intent.getStringExtra(StashReminders.TEXT).orEmpty()
                    store.update(intent.getIntExtra(StashReminders.NOTE, -1)) { note ->
                        StashRemind.settle(note, line, text, later = action == StashReminders.ACTION_LATER, now = System.currentTimeMillis())
                    }
                    context.getSystemService(NotificationManager::class.java)?.cancel(intent.getIntExtra(StashReminders.ID, 0))
                }
                StashReminders.sync(context, store.notes.value)
            } finally { pending.finish() }
        }
    }
}
