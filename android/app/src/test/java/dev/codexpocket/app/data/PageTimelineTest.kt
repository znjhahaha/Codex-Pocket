package dev.codexpocket.app.data

import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** Which turn a page is photographed for, when, and what is kept of the pictures on the phone. */
class PageTimelineTest {
    @get:Rule val folder = TemporaryFolder()
    private fun said(turn: String, id: String) = TimelineItem.from(turn, buildJsonObject { put("id", id); put("type", "agentMessage"); put("text", "好了") }, true)
    private fun edit(turn: String, id: String, status: String = "completed", complete: Boolean = true) = TimelineItem.from(turn, buildJsonObject {
        put("id", id); put("type", "fileChange"); put("status", status)
        put("changes", buildJsonArray { add(buildJsonObject { put("path", "site/index.html"); put("diff", "+a") }) })
    }, complete)
    private fun timeline(vararg items: TimelineItem, active: String? = null, ended: Map<String, String> = emptyMap(), endedAt: Map<String, Long> = emptyMap()) =
        NativeTimeline(items.associateByTo(linkedMapOf()) { it.key }, activeTurn = active, completedTurns = ended.keys,
            turns = (ended.keys + listOfNotNull(active)).associateWith { NativeTurnInfo(it, status = ended[it] ?: "inProgress", completedAtMs = endedAt[it]) })
    private fun capture(turn: String, at: Long, port: Int = 5173, path: String = "/", fresh: Boolean = true, late: Boolean = false, bytes: Long = 0) =
        PageCapture("p$at", turn, port, path, 1080, 2000, 0, 0, false, at, fresh = fresh, late = late, bytes = bytes)

    @Test fun thePageShowsTheLastTurnThatChangedFilesOnceThatTurnIsOver() {
        val done = mapOf("t1" to "completed", "t2" to "completed")
        assertNull("nothing was changed", PageTimelines.due(timeline(said("t1", "a"), ended = done)))
        assertEquals(PageTurn("t1", 7_000), PageTimelines.due(timeline(edit("t1", "e"), said("t1", "a"), ended = done, endedAt = mapOf("t1" to 7_000L))))
        // A later turn that changed nothing leaves the page as the earlier one made it, running or over.
        assertEquals("t1", PageTimelines.due(timeline(edit("t1", "e"), said("t2", "a"), ended = done))?.id)
        assertEquals("t1", PageTimelines.due(timeline(edit("t1", "e"), said("t2", "a"), active = "t2", ended = mapOf("t1" to "completed")))?.id)
        // While a turn that has changed something runs, the page is between two states.
        assertNull(PageTimelines.due(timeline(edit("t1", "e"), edit("t2", "e"), active = "t2", ended = mapOf("t1" to "completed"))))
        assertEquals("t2", PageTimelines.due(timeline(edit("t1", "e"), edit("t2", "e"), ended = done))?.id)
        // A turn that failed or was stopped changed the files all the same; a change refused or unfinished changed none.
        assertEquals("t2", PageTimelines.due(timeline(edit("t1", "e"), edit("t2", "e"), ended = mapOf("t1" to "completed", "t2" to "failed")))?.id)
        assertEquals("t2", PageTimelines.due(timeline(edit("t1", "e"), edit("t2", "e"), ended = mapOf("t1" to "completed", "t2" to "interrupted")))?.id)
        assertEquals("t1", PageTimelines.due(timeline(edit("t1", "e"), edit("t2", "e", status = "declined"), edit("t2", "f", complete = false), ended = done))?.id)
    }

    @Test fun aTurnIsPhotographedOnceAndAgainOnlyWhenAPageNotLoadedSinceIsLoaded() {
        val turn = PageTurn("t2", 9_000)
        // With no turn due, or no preview to ask, nothing is taken.
        assertNull(PageTimelines.order(null, null, null, emptyList(), 5173, "/"))
        // The turn ended in front of the preview: the page on screen was loaded before, and is photographed as it stands.
        assertEquals(PageOrder(turn, fresh = false, late = false), PageTimelines.order(turn, "t1", "t1", emptyList(), 5173, "/"))
        val stale = capture("t2", 10, fresh = false)
        assertNull("the same document is not photographed twice", PageTimelines.order(turn, "t1", "t1", listOf(stale), 5173, "/"))
        // Loaded again, the same page is photographed again; another page of the site is not put in its place.
        assertEquals(PageOrder(turn, fresh = true, late = false), PageTimelines.order(turn, "t1", "t2", listOf(stale), 5173, "/"))
        assertNull(PageTimelines.order(turn, "t1", "t2", listOf(stale), 5173, "/about"))
        assertNull("a picture of the page as loaded after the turn is final", PageTimelines.order(turn, "t1", "t2", listOf(capture("t2", 11)), 5173, "/"))
        // The turn was over before the preview opened: photographed once the page is there, and said to be taken later.
        assertEquals(PageOrder(turn, fresh = true, late = true), PageTimelines.order(turn, "t2", "t2", listOf(capture("t1", 5)), 5173, "/"))
        assertNull(PageTimelines.order(turn, "t2", "t2", listOf(capture("t1", 5), capture("t2", 12, late = true)), 5173, "/"))
        // Another port is another page, with pictures of its own.
        assertEquals(PageOrder(turn, fresh = true, late = true), PageTimelines.order(turn, "t2", "t2", listOf(capture("t2", 12)), 3000, "/"))
    }

    @Test fun aTurnKeepsOnePictureOfAPageAndTheOldestGoBeyondTwentyFour() {
        val kept = (1..24L).map { capture("t$it", it) }
        val (same, replaced) = PageTimelines.add(kept, capture("t24", 99))
        assertEquals(24, same.size); assertEquals(listOf("p24"), replaced.map { it.id }); assertEquals("p99", same.last().id)
        val (next, dropped) = PageTimelines.add(kept, capture("t25", 25))
        assertEquals(24, next.size); assertEquals(listOf("p1"), dropped.map { it.id })
        assertEquals((2..25L).map { "p$it" }, next.map { it.id })
        // The same turn on another port is another picture.
        assertEquals(2, PageTimelines.add(listOf(capture("t1", 1)), capture("t1", 2, port = 3000)).first.size)
        assertEquals(PageTimelines.MAX_CAPTURES, 24)
    }

    @Test fun overTheBudgetTheOldestGoWhicheverConversationTheyAreOfAndTheNewestStays() {
        val all = listOf("a" to capture("t1", 1, bytes = 40), "b" to capture("t1", 2, bytes = 40), "a" to capture("t2", 3, bytes = 40), "b" to capture("t2", 4, bytes = 40))
        assertEquals(emptyList<Pair<String, PageCapture>>(), PageTimelines.overflow(all, 160))
        assertEquals(listOf("p1", "p2"), PageTimelines.overflow(all, 100).map { it.second.id })
        assertEquals("one picture larger than everything allowed is still kept", listOf("p1", "p2", "p3"), PageTimelines.overflow(all, 10).map { it.second.id })
    }

    private val chat = ThreadKey("computer", "store", "chat")
    private fun store(limit: Int = 24, budget: Long = PageTimelines.MAX_BYTES) = PageTimelineStore(File(folder.root, "local"), limit, budget)

    @Test fun picturesAreKeptUnderTheConversationAndReadBackByANewStore() {
        val first = store()
        assertEquals(emptyList<PageCapture>(), first.read(chat))
        val saved = first.add(chat, capture("t1", 1_000, path = "/cart"), ByteArray(300) { 1 })
        assertEquals(300, saved.bytes); assertTrue(first.file(chat, saved).isFile); assertEquals(300, first.file(chat, saved).length())
        assertTrue("under the port it is of", first.file(chat, saved).parentFile!!.name == "5173")
        assertEquals(listOf(saved), first.captures.value[chat])
        val other = ThreadKey("computer", "store", "other")
        first.add(other, capture("t1", 2_000), ByteArray(10))
        assertEquals(listOf(saved), store().read(chat))
        assertEquals(1, store().read(other).size)
        // A later picture of the same turn takes the first one's place, file and all.
        val again = first.add(chat, capture("t1", 3_000, path = "/cart"), ByteArray(200))
        assertFalse(first.file(chat, saved).exists())
        assertEquals(listOf(again), store().read(chat))
    }

    @Test fun aConversationKeepsNoMoreThanItsLimitAndTheLocationNoMoreThanItsBudget() {
        val few = store(limit = 3)
        val saved = (1..5L).map { few.add(chat, capture("t$it", it * 1_000), ByteArray(50)) }
        assertEquals(saved.takeLast(3), few.read(chat))
        assertEquals(listOf(false, false, true, true, true), saved.map { few.file(chat, it).exists() })
        // The budget is for every conversation of the location together: an old picture elsewhere goes first.
        val tight = PageTimelineStore(File(folder.root, "tight"), 24, budget = 250)
        val other = ThreadKey("computer", "store", "other")
        val old = tight.add(other, capture("t1", 1_000), ByteArray(100))
        val mine = tight.add(chat, capture("t1", 2_000), ByteArray(100))
        val newest = tight.add(chat, capture("t2", 3_000), ByteArray(100))
        assertFalse(tight.file(other, old).exists())
        assertEquals(emptyList<PageCapture>(), tight.captures.value[other])
        assertEquals(listOf(mine, newest), tight.read(chat))
        assertEquals(emptyList<PageCapture>(), PageTimelineStore(File(folder.root, "tight")).read(other))
    }

    @Test fun forgettingAComputerRemovesItsPicturesAndNoOneElses() {
        val store = store()
        val elsewhere = ThreadKey("another", "store", "chat")
        val mine = store.add(chat, capture("t1", 1_000), ByteArray(20))
        val theirs = store.add(elsewhere, capture("t1", 2_000), ByteArray(20))
        store.forget("computer")
        assertFalse(store.file(chat, mine).exists())
        assertEquals(emptyList<PageCapture>(), store.read(chat))
        assertEquals(emptyList<PageCapture>(), store().read(chat))
        assertTrue(store.file(elsewhere, theirs).isFile)
        assertEquals(listOf(theirs), store().read(elsewhere))
        // Nothing of the computer is left under the location's folder.
        assertEquals(1, File(folder.root, "local").listFiles()!!.size)
    }

    @Test fun anIndexIsReadOnlyForWhatItCanSafelyName() {
        val store = store()
        val saved = store.add(chat, capture("t1", 1_000), ByteArray(20))
        val index = store.file(chat, saved).parentFile!!.parentFile!!.resolve("index.json")
        val o = pocketJson.parseToJsonElement(index.readText()).jsonObject
        val outside = JsonObject(saved.json() + ("id" to JsonPrimitive("../../escape")))
        val missing = JsonObject(saved.json() + ("id" to JsonPrimitive("gone")))
        index.writeText(JsonObject(o + ("captures" to JsonArray(o.getValue("captures").jsonArray + outside + missing))).toString())
        // An id that is no file name of ours is not followed, and a picture that is gone is not listed.
        assertEquals(listOf(saved), store().read(chat))
        index.writeText("not json")
        assertEquals(emptyList<PageCapture>(), store().read(chat))
    }

    @Test fun aPictureIsWrittenDownWithEverythingNeededToLayItOverAnother() {
        val one = PageCapture("abc123", "t1", 5173, "/cart?x=1#top", 1080, 2000, 0, 640, true, 5_000, 4_000, fresh = false, late = true, bytes = 12)
        assertEquals(one, PageCapture.read(one.json()))
        assertEquals(4_000, one.time)
        assertEquals(5_000, one.copy(endedAt = null).time)
        assertTrue(one.sameView(one.copy(id = "z", turn = "t2", takenAt = 9)))
        assertFalse(one.sameView(one.copy(y = 0)))
        assertFalse(one.sameView(one.copy(path = "/")))
        assertNull(PageCapture.read(JsonObject(one.json() + ("id" to JsonPrimitive("A/B")))))
    }
}
