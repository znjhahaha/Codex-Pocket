package dev.codexpocket.app

import android.content.Context
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.test.core.app.ApplicationProvider
import dev.codexpocket.app.data.ChatEntity
import dev.codexpocket.app.data.PocketState
import dev.codexpocket.app.data.RuntimeInfo
import dev.codexpocket.app.data.ThreadKey
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

// A plain application: PocketApplication publishes shortcuts of its own from other threads as it starts, and
// Robolectric's shortcut list is not safe to read while one of them writes to it.
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
class ConversationShortcutsTest {
    private val context: Context = ApplicationProvider.getApplicationContext()
    private fun chat(id: String, title: String, updated: Long, cwd: String = "D:/Work/pocket", computer: String = "pc", archived: Boolean = false, status: String = "completed") =
        ChatEntity(ThreadKey(computer, "store", id), "desktop", "desktop", title, "", cwd, updated, status, false, archived = archived)

    @Test fun theNewestConversationsOfThisComputerAreOfferedAndArchivedOnesAreNot() {
        val chats = listOf(chat("old", "旧的", 10), chat("gone", "已归档", 90, archived = true), chat("other", "别的电脑", 80, computer = "pc-2"),
            chat("a", "  修复  登录\n流程 ", 50), chat("b", "", 40, cwd = ""), chat("c", "第三条", 30), chat("a", "同一条的旧副本", 5))
        val picked = ConversationShortcuts.pick(PocketState(chats = chats, computerId = "pc"))
        assertEquals(listOf("a", "b", "c"), picked.map { ThreadKey.decode(it.key).nativeId })
        // A title is one line; a conversation without one still has a name, and the project follows it.
        assertEquals("修复 登录 流程", picked[0].label)
        assertEquals("修复 登录 流程 · pocket", picked[0].long)
        assertEquals("未命名对话", picked[1].label)
        assertEquals("未命名对话", picked[1].long)
        assertTrue(ConversationShortcuts.pick(PocketState(chats = listOf(chat("x", "长".repeat(80), 1)), computerId = "pc")).single().label.length <= 24)
    }

    @Test fun theMenuFollowsTheConversationsAndGivesUpTheEntriesItNoLongerHas() {
        val three = ConversationShortcuts.pick(PocketState(chats = listOf(chat("a", "甲", 3), chat("b", "乙", 2), chat("c", "丙", 1)), computerId = "pc"))
        ConversationShortcuts.publish(context, three)
        fun menu() = ShortcutManagerCompat.getDynamicShortcuts(context).filter { it.id.startsWith("chat_") }.sortedBy { it.id }
        assertEquals(listOf("甲", "乙", "丙"), menu().map { it.shortLabel.toString() })
        // Each entry opens its conversation the way a notification does.
        assertEquals(three.map { it.key }, menu().map { it.intent.getStringExtra("pocketChat") })
        assertEquals(MainActivity::class.java.name, menu().first().intent.component?.className)
        ConversationShortcuts.publish(context, three.drop(2))
        assertEquals(listOf("丙"), menu().map { it.shortLabel.toString() })
        ConversationShortcuts.publish(context, emptyList())
        assertTrue(menu().isEmpty())
    }

    @Test fun theStandingNotificationSaysWhatTheConversationsAreDoingOnlyWhileConnected() {
        val runtime = RuntimeInfo("desktop", "desktop", "v", "store", true, emptySet(), null)
        val chats = listOf(chat("r1", "运行中", 3, status = "inProgress"), chat("r2", "也在运行", 2, status = "active"),
            chat("w", "等待", 1, status = "waitingOnApproval"), chat("done", "完成", 0), chat("ar", "归档的在运行", 0, archived = true, status = "inProgress"))
        val connected = context.getString(R.string.delivery_watch_connected)
        val state = PocketState(paired = true, online = true, computerId = "pc", runtimes = listOf(runtime), chats = chats)
        assertEquals("$connected · 2 个会话运行中 · 1 个等待你确认", watchStatusText(context, state))
        assertEquals(connected, watchStatusText(context, state.copy(chats = chats.takeLast(2))))
        // Offline, the last known states are not passed off as what is happening now.
        assertEquals(context.getString(R.string.delivery_watch_offline), watchStatusText(context, state.copy(online = false)))
    }
}
