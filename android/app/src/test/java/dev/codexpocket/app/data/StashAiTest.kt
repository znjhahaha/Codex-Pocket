package dev.codexpocket.app.data

import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class StashAiTest {
    @get:Rule val folder = TemporaryFolder()
    private val calls = mutableListOf<Pair<StashAction, String>>()
    private var replies = ArrayDeque<String>()
    private var offline = false
    private lateinit var store: StashStore
    private var beforeReply: suspend () -> Unit = {}

    private fun ai(): StashAi {
        store = StashStore(folder.root)
        runBlocking { store.reload() }
        return StashAi(store, call = { action, text, _, _ ->
            if (offline) throw StashAiOffline()
            calls += action to text
            beforeReply()
            replies.removeFirst()
        })
    }

    private fun note(body: String) = runBlocking { store.save(store.draft().copy(body = body))!! }

    @Test fun clarifyReplacesTheBodyMovesTheNoteOnAndCanBeUndone() = runBlocking {
        val ai = ai(); val note = note("修 登录")
        replies += "## 需求\n修复登录"
        ai.enqueue(note, StashAction.Clarify); ai.drain()
        val after = store.note(note.id)!!
        assertEquals("## 需求\n修复登录", after.body)
        assertEquals(StashStatus.Ready, after.status)
        assertTrue(ai.undo(note.id))
        assertEquals("修 登录", store.note(note.id)!!.body)
    }

    @Test fun aResultIsDroppedWhenTheNoteChangedMeanwhile() = runBlocking {
        val ai = ai(); val note = note("原文")
        replies += "改写"
        beforeReply = { store.update(note.id) { it.copy(body = "用户又改了") } }
        ai.enqueue(note, StashAction.Clarify); ai.drain()
        assertEquals("用户又改了", store.note(note.id)!!.body)
        assertTrue(ai.state.value.messages.single().text.contains("改过"))
        assertTrue(ai.state.value.jobs.isEmpty())
    }

    @Test fun polishThatGrowsTooMuchOrLosesAnImageIsNotTaken() = runBlocking {
        val ai = ai(); val note = note("短句 ![a](1/a.png)")
        replies += "短句 ![a](1/a.png)" + "扩写".repeat(40)
        ai.enqueue(note, StashAction.Polish); ai.drain()
        assertEquals("短句 ![a](1/a.png)", store.note(note.id)!!.body)
        replies += "短句。"
        ai.enqueue(store.note(note.id)!!, StashAction.Polish); ai.drain()
        assertEquals("短句 ![a](1/a.png)", store.note(note.id)!!.body)
        assertEquals(2, ai.state.value.messages.size)
    }

    @Test fun polishOfASelectionReplacesOnlyThatText() = runBlocking {
        val ai = ai(); val note = note("第一句。第二局错字。")
        replies += "第二句没有错字。"
        ai.enqueue(note, StashAction.Polish, 4, 10); ai.drain()
        assertEquals(listOf(StashAction.Polish to "第二局错字。"), calls)
        assertEquals("第一句。第二句没有错字。", store.note(note.id)!!.body)
    }

    @Test fun clarifyThatDropsAnImageIsTriedOnceMore() = runBlocking {
        val ai = ai(); val note = note("看图 ![s](1/s.png)")
        replies += "没有图"; replies += "需求 ![s](1/s.png)"
        ai.enqueue(note, StashAction.Clarify); ai.drain()
        assertEquals(2, calls.size)
        assertEquals("需求 ![s](1/s.png)", store.note(note.id)!!.body)
    }

    @Test fun titleIsTrimmedToOneLine() = runBlocking {
        val ai = ai(); val note = note("内容")
        replies += "「首屏加载优化」\n多余解释"
        ai.enqueue(note, StashAction.Title); ai.drain()
        assertEquals("首屏加载优化", store.note(note.id)!!.title)
    }

    @Test fun offlineKeepsTheJobQueuedAcrossRestarts() = runBlocking {
        val ai = ai(); val note = note("内容")
        offline = true
        ai.enqueue(note, StashAction.Title); ai.drain()
        assertEquals(1, ai.state.value.jobs.size)
        assertNull("one request per action at a time", ai.enqueue(note, StashAction.Title))
        val restarted = StashAi(store, call = { _, _, _, _ -> "新标题" })
        assertEquals(1, restarted.state.value.jobs.size)
        restarted.drain()
        assertEquals("新标题", store.note(note.id)!!.title)
        assertTrue(restarted.state.value.jobs.isEmpty())
    }
}
