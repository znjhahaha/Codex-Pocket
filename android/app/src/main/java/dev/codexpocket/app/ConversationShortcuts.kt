package dev.codexpocket.app

import android.content.Context
import android.content.Intent
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import dev.codexpocket.app.data.PocketState
import dev.codexpocket.app.ui.homeUpdatedAtMillis
import dev.codexpocket.app.ui.projectName

/** One entry of the launcher's long-press menu: a conversation to go straight back into. */
internal data class ConversationShortcut(val key: String, val label: String, val long: String)

/**
 * The conversations worked in last are a long press on the app's icon away. The entries are dynamic, so every build
 * variant points at its own package, and they follow the conversations: one that is archived or gone leaves the menu.
 * The entry carries the conversation's key in the same extra a notification uses (`pocketChat`), so opening one is
 * the path that already exists.
 */
internal object ConversationShortcuts {
    /** The launcher shows four or five entries in all, and one of them is "记一条". */
    const val Slots = 3
    private fun id(slot: Int) = "chat_$slot"

    /** The newest conversations of the computer in use that are not archived, named by title with the project after it. */
    fun pick(state: PocketState): List<ConversationShortcut> = state.chats.asSequence()
        .filter { !it.archived && (state.computerId.isBlank() || it.key.computerId == state.computerId) }
        .sortedWith(compareByDescending<dev.codexpocket.app.data.ChatEntity> { homeUpdatedAtMillis(it.updatedAt) }.thenBy { it.key.encoded })
        .distinctBy { it.key.encoded }.take(Slots)
        .map { chat ->
            val title = chat.title.trim().replace(Regex("\\s+"), " ").ifBlank { tr("未命名对话") }
            val project = projectName(chat.cwd).trim()
            ConversationShortcut(chat.key.encoded, title.take(24), if (project.isBlank()) title.take(48) else "${title.take(36)} · $project")
        }.toList()

    fun publish(context: Context, shortcuts: List<ConversationShortcut>) {
        runCatching {
            shortcuts.take(Slots).forEachIndexed { slot, shortcut ->
                ShortcutManagerCompat.pushDynamicShortcut(context, ShortcutInfoCompat.Builder(context, id(slot))
                    .setShortLabel(shortcut.label).setLongLabel(shortcut.long).setRank(slot + 1)
                    .setIcon(IconCompat.createWithResource(context, R.drawable.ic_chat_shortcut))
                    .setIntent(Intent(context, MainActivity::class.java).setAction(Intent.ACTION_VIEW)
                        .putExtra("pocketChat", shortcut.key).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP))
                    .build())
            }
            ShortcutManagerCompat.removeDynamicShortcuts(context, (shortcuts.size.coerceAtMost(Slots) until Slots).map(::id))
        }
    }
}
