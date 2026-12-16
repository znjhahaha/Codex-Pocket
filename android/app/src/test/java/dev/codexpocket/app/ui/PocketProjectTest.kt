package dev.codexpocket.app.ui

import dev.codexpocket.app.data.*
import org.junit.Assert.*
import org.junit.Test

class PocketProjectTest {
    private val key = ThreadKey("machine","store","native")
    private val chat = ChatEntity(key,"runtime","desktop","chat","","project",0L,"idle",false)
    private val first = Follow(key,"one","first","project",listOf("a"),ended = true)

    @Test fun followOnlyLinksExplicitTurnsOfThisThread() {
        assertEquals(first,Follow.read(first.json()))
        assertEquals(first,first.attach(key.copy(computerId="other"),"b"))
        assertEquals(first,first.attach(key,""))
        val linked = first.attach(key,"b")
        assertFalse(linked.ended)
        val rows = listOf(TimelineItem("a","user","userMessage","hello"),
            TimelineItem("b","answer","agentMessage","done"),
            TimelineItem("a","cmd","commandExecution","private"),
            TimelineItem("other","user","userMessage","unrelated"))
        assertEquals("first\nuserMessage: hello\nagentMessage: done",linked.evidence(NativeTimeline(items=rows.associateBy { it.key })))
    }

    @Test fun ordinaryTurnsDoNotOverwriteEitherTask() {
        val running = NativeTimeline(activeTurn = "b")
        val state = PocketState(computerId = key.computerId,selected = chat,online = true,
            runtimes = listOf(RuntimeInfo("runtime","desktop","1","store",true,emptySet(),null)),
            chats = listOf(chat),timeline = running)
        val second = first.copy(message = "two",turns = listOf("z"),accepted = true)
        val both = listOf(first,second)
        val rows = taskRows(state,both) { null }
        assertEquals(listOf(Lane.Active,Lane.Review,Lane.Done),rows.map { it.lane })
        assertNull(rows.first().follow)
        assertEquals(0,rows.first().total)
        val next = first.attach(key,"b")
        assertEquals(listOf(next,second),taskRows(state,listOf(next,second)) { null }.map { it.follow })
    }

    @Test fun structuredBlocksOnly() {
        assertNull(parseWidget("<html/>"))
        assertNull(parseWidget("""{"title":"bad","type":"arbitrary"}"""))
        assertNull(parseWidget("""{"title":"bad","type":"form","fields":[{"label":"x","type":"slider","min":2,"max":1}]}"""))
        val demo = parseWidget("""{"title":"fade","type":"animation"}""")!!
        assertEquals(listOf("300","42"),demo.fields.map { it.default })
        val chart = parseWidget("""{"title":"plot","type":"chart","series":[{"label":"a","values":[1,-1]}]}""")!!
        assertEquals(listOf(1f,-1f),chart.series.single().second)
    }

    @Test fun sharingStripsTargetsPathsAndIdentifiers() {
        assertEquals("81 字/秒。",shareClean("81 字/秒。"))
        assertEquals("1/3",shareClean("1/3"))
        val text = shareClean("""[project](file:///private) D:\secret\file /home/me deviceId: token""")
        assertTrue(text.contains("project"))
        listOf("private","secret","home","token").forEach { assertFalse(text.contains(it)) }
    }
}
