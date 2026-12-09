package dev.codexpocket.app.data

import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

/** Which page a swipe from the conversation would open, and when it is worth saying so. */
class PreviewOffersTest {
    private fun said(turn: String, id: String, text: String, complete: Boolean = true) =
        TimelineItem.from(turn, buildJsonObject { put("id", id); put("type", "agentMessage"); put("text", text) }, complete)
    private fun asked(turn: String, id: String, text: String) = TimelineItem.from(turn, buildJsonObject {
        put("id", id); put("type", "userMessage"); put("content", buildJsonArray { add(buildJsonObject { put("type", "text"); put("text", text) }) })
    }, true)
    private fun edit(turn: String, id: String, status: String = "completed", complete: Boolean = true, changes: Int = 1) = TimelineItem.from(turn, buildJsonObject {
        put("id", id); put("type", "fileChange"); put("status", status)
        put("changes", buildJsonArray { repeat(changes) { add(buildJsonObject { put("path", "demo/style.css"); put("diff", "+a") }) } })
    }, complete)
    private fun timeline(vararg items: TimelineItem, active: String? = null, ended: Map<String, String> = emptyMap()) =
        NativeTimeline(items.associateBy { it.key }, activeTurn = active, turns = ended.mapValues { NativeTurnInfo(it.key, status = it.value) })

    @Test fun aPageCodexWroteTheAddressOfIsReadFromItsLatestFinishedWords() {
        val now = timeline(
            said("t1", "a", "旧服务在 http://localhost:3000 。"),
            asked("t2", "u", "看看 http://localhost:9999"),
            said("t2", "b", "已在后台启动，打开 http://127.0.0.1:5180/ 查看；接口在 localhost:5181。"),
            said("t3", "c", "改好了，刷新 http://localhost:5180/cart 即可。"),
            // Half an address is another port: a message still being written is not read.
            said("t3", "d", "另见 http://localhost:51", complete = false))
        // The last named first, each once; the reader's own words and turns long past are not Codex's offer.
        assertEquals(listOf(5180, 5181), PreviewOffers.mentioned(now))
        // Another computer's address, or a local-looking piece of one, is not a page here.
        assertEquals(emptyList<Int>(), PreviewOffers.mentioned(timeline(said("t1", "a", "见 https://example.com/localhost:8080 和 http://192.168.1.5:3000"))))
        assertEquals(emptyList<Int>(), PreviewOffers.mentioned(NativeTimeline()))
    }

    @Test fun aRunningTerminalsPageComesFirstThenOneThatAnsweredThenTheLastLookedAt() {
        assertEquals(PreviewOffer(4173, PreviewOffer.Source.Serving), PreviewOffers.offer(4173, listOf(5180), 5180, 3000))
        assertEquals(PreviewOffer(5180, PreviewOffer.Source.Mentioned), PreviewOffers.offer(null, listOf(5180), 5180, 3000))
        // Named but not known to answer, it is not offered; nor is one that answered once and is no longer spoken of.
        assertEquals(PreviewOffer(3000, PreviewOffer.Source.Last), PreviewOffers.offer(null, listOf(5180), null, 3000))
        assertEquals(PreviewOffer(3000, PreviewOffer.Source.Last), PreviewOffers.offer(null, listOf(8080), 5180, 3000))
        assertNull(PreviewOffers.offer(null, listOf(5180), null, null))
        // The computer is asked about the terminal's page, else the one named last.
        assertEquals(4173, PreviewOffers.candidate(4173, listOf(5180)))
        assertEquals(5180, PreviewOffers.candidate(null, listOf(5180, 5181)))
        assertNull(PreviewOffers.candidate(null, emptyList()))
    }

    @Test fun aTurnIsWorthAnotherLookAtThePageOnlyWhenItEndedWellHavingChangedFiles() {
        val done = mapOf("t1" to "completed")
        assertTrue(PreviewOffers.changed(timeline(edit("t1", "e"), ended = done), "t1"))
        // Nothing changed, a change refused or still being made, another turn's change, a turn stopped or failed.
        assertFalse(PreviewOffers.changed(timeline(said("t1", "a", "没有要改的"), ended = done), "t1"))
        assertFalse(PreviewOffers.changed(timeline(edit("t1", "e", status = "declined"), ended = done), "t1"))
        assertFalse(PreviewOffers.changed(timeline(edit("t1", "e", complete = false), ended = done), "t1"))
        assertFalse(PreviewOffers.changed(timeline(edit("t1", "e", changes = 0), ended = done), "t1"))
        assertFalse(PreviewOffers.changed(timeline(edit("t0", "e"), ended = done), "t1"))
        assertFalse(PreviewOffers.changed(timeline(edit("t1", "e"), ended = mapOf("t1" to "interrupted")), "t1"))
        assertFalse(PreviewOffers.changed(timeline(edit("t1", "e")), "t1"))
    }
}
