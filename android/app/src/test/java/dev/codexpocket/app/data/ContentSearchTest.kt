package dev.codexpocket.app.data

import dev.codexpocket.wire.WireException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.serialization.json.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

/** What is asked of the computer as the search field changes, how its answer is read, and where a message found is in what the phone holds. */
class ContentSearchTest {
    // Unconfined: whatever is let go below has run its course by the time the line returns.
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
    private var online = true
    private var computer = "pc"
    private val waits = mutableListOf<Long>()
    private val typing = mutableListOf<CompletableDeferred<Unit>>()
    private val asked = mutableListOf<JsonObject>()
    private val answers = mutableListOf<CompletableDeferred<JsonObject>>()
    private val search = ContentSearch(scope, available = { online }, computer = { computer },
        request = { params -> asked += params; CompletableDeferred<JsonObject>().also { answers += it }.await() },
        pause = { millis -> waits += millis; CompletableDeferred<Unit>().also { typing += it }.await() })
    @After fun stop() { scope.cancel() }

    private fun hit(snippet: String, start: Int, end: Int, role: String = "assistant", turn: String = "t1", item: String = "i1") = buildJsonObject {
        put("role", role); put("snippet", snippet); put("start", start); put("end", end); put("turnId", turn); put("itemId", item); put("at", 7)
    }
    private fun row(id: String, vararg hits: JsonObject, store: String = "store", count: Int? = null) = buildJsonObject {
        put("configStoreId", store); put("id", id); put("name", "Title $id"); put("cwd", "D:/work"); put("updatedAt", 5); put("archived", false)
        put("hits", JsonArray(hits.toList())); count?.let { put("hitCount", it) }
    }
    private fun reply(vararg rows: JsonObject, cursor: String? = null, truncated: Boolean = false) = buildJsonObject {
        put("data", JsonArray(rows.toList())); put("truncated", truncated); if (cursor != null) put("nextCursor", cursor) else put("nextCursor", JsonNull)
    }
    private val state get() = search.state.value

    @Test fun typingIsWaitedOutAndOnlyTheWordsLeftStandingAreAsked() {
        search.search(" alpha ", false)
        assertEquals(ContentSearchState(query = "alpha", loading = true), state)
        assertEquals(listOf(ContentSearch.DEBOUNCE_MILLIS), waits)
        assertTrue("nothing is asked while typing goes on", asked.isEmpty())
        search.search("alpha beta", false)
        assertEquals(2, waits.size)
        // The wait of the words typed over ends in nothing; the one of the words left standing asks.
        typing[0].complete(Unit)
        assertTrue(asked.isEmpty())
        typing[1].complete(Unit)
        assertEquals(listOf(buildJsonObject { put("query", "alpha beta"); put("archived", false); put("limit", ContentSearch.LIMIT) }), asked)
        answers[0].complete(reply(row("a", hit("alpha beta", 0, 10))))
        assertEquals("alpha beta", state.query)
        assertFalse(state.loading)
        assertEquals(listOf(ThreadKey("pc", "store", "a")), state.matches.map { it.key })
        // The same words again are not asked again.
        search.search("alpha beta", false)
        assertEquals(2, waits.size)
    }

    @Test fun anAnswerToWordsSinceReplacedIsDropped() {
        search.search("first", false)
        typing[0].complete(Unit)
        search.search("second", false)
        typing[1].complete(Unit)
        assertEquals(listOf("first", "second"), asked.map { it.string("query") })
        // The request already sent is not cancelled, only its answer is not taken.
        answers[0].complete(reply(row("old", hit("first", 0, 5))))
        assertTrue(state.loading)
        assertTrue(state.matches.isEmpty())
        answers[1].complete(reply(row("new", hit("second", 0, 6))))
        assertEquals(listOf("new"), state.matches.map { it.key.nativeId })
        assertFalse(state.loading)
    }

    @Test fun moreGoesOnFromWhereTheComputerStoppedAndKeepsOneRowForAConversation() {
        search.search("needle", true)
        typing[0].complete(Unit)
        answers[0].complete(reply(row("a", hit("a needle", 2, 8, item = "i1"), count = 1), cursor = "c1"))
        assertTrue(state.more); assertFalse(state.truncated); assertFalse(state.loading); assertTrue(state.archived)
        assertEquals("another page is the reader's to ask for", 1, asked.size)
        search.more()
        assertEquals("going on is not typing: it is asked at once", 1, waits.size)
        assertEquals(buildJsonObject { put("query", "needle"); put("archived", true); put("limit", ContentSearch.LIMIT); put("cursor", "c1") }, asked[1])
        assertTrue(state.loading)
        search.more()
        assertEquals("not asked twice while the answer is on its way", 2, asked.size)
        answers[1].complete(reply(row("a", hit("needle again", 0, 6, item = "i2"), count = 2), row("b", hit("needle", 0, 6))))
        assertEquals(listOf("a", "b"), state.matches.map { it.key.nativeId })
        assertEquals(listOf("i1", "i2"), state.matches[0].hits.map { it.itemId })
        assertEquals(3, state.matches[0].hitCount)
        assertFalse(state.more); assertFalse(state.truncated); assertFalse(state.loading)
        search.more()
        assertEquals("there is nothing further to go on to", 2, asked.size)
    }

    @Test fun aSearchTheComputerStoppedForItsTimeGoesOnByItselfAFewTimesAndThenAsksTheReader() {
        search.search("needle", false)
        typing[0].complete(Unit)
        // Its time was up before it found anything: it is asked again at once, from where it stopped.
        answers[0].complete(reply(cursor = "c1", truncated = true))
        assertEquals(2, asked.size); assertEquals("c1", asked[1].string("cursor"))
        assertEquals("going on is not typing", 1, waits.size)
        assertTrue(state.loading); assertTrue(state.more); assertTrue(state.truncated)
        search.more()
        assertEquals("nothing for the reader to ask while it goes on by itself", 2, asked.size)
        // What it finds is shown as it comes, and it still goes on.
        answers[1].complete(reply(row("a", hit("a needle", 2, 8)), cursor = "c2", truncated = true))
        assertEquals(listOf("a"), state.matches.map { it.key.nativeId }); assertTrue(state.loading)
        for (n in 2 until ContentSearch.ROUNDS) {
            assertEquals("c$n", asked[n].string("cursor"))
            answers[n].complete(reply(cursor = "c${n + 1}", truncated = true))
        }
        // After so many requests the reader is asked whether to go on.
        assertEquals(ContentSearch.ROUNDS, asked.size)
        assertFalse(state.loading); assertTrue(state.more); assertTrue(state.truncated)
        assertEquals(listOf("a"), state.matches.map { it.key.nativeId })
        // Their "go on" gets as far again, and ends where the computer has read everything.
        search.more()
        assertEquals("c${ContentSearch.ROUNDS}", asked[ContentSearch.ROUNDS].string("cursor"))
        answers[ContentSearch.ROUNDS].complete(reply(row("b", hit("needle", 0, 6)), cursor = "c9", truncated = true))
        assertTrue(state.loading)
        answers[ContentSearch.ROUNDS + 1].complete(reply(row("c", hit("needle", 0, 6))))
        assertEquals(listOf("a", "b", "c"), state.matches.map { it.key.nativeId })
        assertFalse(state.loading); assertFalse(state.more); assertFalse(state.truncated)
        assertEquals(ContentSearch.ROUNDS + 2, asked.size)
    }

    @Test fun wordsTypedWhileASearchGoesOnByItselfEndIt() {
        search.search("needle", false)
        typing[0].complete(Unit)
        answers[0].complete(reply(row("a", hit("a needle", 2, 8)), cursor = "c1", truncated = true))
        assertEquals(2, asked.size)
        search.search("needles", false)
        typing[1].complete(Unit)
        // The answer to the round already asked is dropped, and no further round of the old words is asked.
        answers[1].complete(reply(row("old", hit("needle", 0, 6)), cursor = "c2", truncated = true))
        assertEquals(listOf("needle", "needle", "needles"), asked.map { it.string("query") })
        assertNull(asked[2]["cursor"])
        answers[2].complete(reply(row("new", hit("needles", 0, 7))))
        assertEquals(listOf("new"), state.matches.map { it.key.nativeId }); assertFalse(state.loading)
        assertEquals(3, asked.size)
    }

    @Test fun nothingIsAskedOfAComputerThatCannotSearchNorOfWordsTooShortOrTooLong() {
        online = false
        search.search("needle", false)
        assertEquals(ContentSearchState(), state)
        online = true
        search.search("n", false)
        search.search("  n  ", false)
        search.search("n".repeat(ContentSearch.MAX_CHARACTERS + 1), false)
        assertEquals(ContentSearchState(), state)
        assertTrue(waits.isEmpty()); assertTrue(asked.isEmpty())
        // Two characters are enough, however many code units they take.
        search.search("😀😀", false)
        assertEquals(1, waits.size)
        typing[0].complete(Unit)
        answers[0].complete(reply(row("a", hit("😀😀", 0, 2)), cursor = "c1"))
        assertTrue(state.more)
        // The computer went away meanwhile: nothing more is asked of it, and what was found is put away.
        online = false
        search.more()
        assertEquals(1, asked.size)
        search.search("😀😀!", false)
        assertEquals(ContentSearchState(), state)
    }

    @Test fun aFailedSearchStopsWaitingAndIsAskedAgainForTheSameWords() {
        search.search("needle", false)
        typing[0].complete(Unit)
        answers[0].completeExceptionally(WireException("timeout", "Timeout"))
        assertEquals(ContentSearchState(query = "needle"), state)
        search.search("needle", false)
        assertEquals(2, waits.size)
        // An answer for another computer than the one now paired is not this one's.
        typing[1].complete(Unit)
        computer = "other"
        answers[1].complete(reply(row("a", hit("needle", 0, 6))))
        assertTrue(state.matches.isEmpty())
    }

    @Test fun aHitsPlaceIsCountedInCharactersByTheComputerAndInCodeUnitsHere() {
        // The emoji is one character to the computer and two code units to a Kotlin string.
        val found = contentHit(hit("😀 hello world", 2, 7, role = "user"))!!
        assertEquals("hello", found.snippet.substring(found.start, found.end))
        assertEquals(3 to 8, found.start to found.end)
        assertEquals(ContentHit("user", "😀 hello world", 3, 8, "t1", "i1", 7), found)
        val whole = contentHit(hit("答案是 😀😀", 4, 6))!!
        assertEquals("😀😀", whole.snippet.substring(whole.start, whole.end))
        // Whoever said it that is not the reader is the assistant; a place past the end is held to the end.
        assertEquals("assistant", contentHit(hit("abc", 0, 1, role = "agent"))!!.role)
        assertEquals(3 to 3, contentHit(hit("abc", 9, 2))!!.let { it.start to it.end })
        assertNull(contentHit(hit("", 0, 0)))
        assertNull(contentHit(buildJsonObject { put("snippet", "abc"); put("turnId", " "); put("itemId", "") })!!.let { it.turnId ?: it.itemId })
    }

    @Test fun aConversationWithNothingToShowForItIsNoRow() {
        val rows = contentMatches(reply(
            row("a", hit("one", 0, 3, item = "1"), hit("two", 0, 3, item = "2"), hit("three", 0, 5, item = "3"), hit("four", 0, 4, item = "4"), count = 9),
            row("nothing"), row("blank", hit("", 0, 0)), row("", hit("no id", 0, 2)), row("homeless", hit("no store", 0, 2), store = ""),
            row("b", hit("only", 0, 4))), "pc")
        assertEquals(listOf("a", "b"), rows.map { it.key.nativeId })
        val first = rows[0]
        assertEquals(ThreadKey("pc", "store", "a"), first.key)
        assertEquals("history:store" to "desktop", first.runtimeId to first.source)
        assertEquals("Title a" to "D:/work", first.title to first.cwd)
        assertEquals("no more lines are kept than a row can lead to", listOf("1", "2", "3"), first.hits.map { it.itemId })
        assertEquals(9, first.hitCount)
        // A count the computer did not give, or gave too low, is at least what is shown.
        assertEquals(1, rows[1].hitCount)
        assertEquals(2, contentMatches(reply(row("c", hit("x", 0, 1, item = "1"), hit("y", 0, 1, item = "2"), count = 1)), "pc").single().hitCount)
    }

    @Test fun aConversationThatComesAgainKeepsItsOneRow() {
        fun match(id: String, vararg items: String, count: Int = items.size) = ContentMatch(ThreadKey("pc", "store", id), "history:store", "desktop", id, "", 0, false,
            items.map { ContentHit("assistant", it, 0, 1, "t1", it) }, count)
        val merged = mergeContentMatches(listOf(match("a", "1", "2"), match("b", "1")), listOf(match("c", "1"), match("a", "2", "3", "4", count = 5)))
        assertEquals("in the order they were first found", listOf("a", "b", "c"), merged.map { it.key.nativeId })
        assertEquals("a line already shown is not shown twice, and no more are kept than before", listOf("1", "2", "3"), merged[0].hits.map { it.itemId })
        assertEquals(7, merged[0].hitCount)
        assertEquals(match("b", "1"), merged[1])
    }

    private fun message(turn: String, id: String, text: String, user: Boolean = false) = TimelineItem.from(turn, buildJsonObject {
        put("id", id)
        if (user) { put("type", "userMessage"); put("content", buildJsonArray { add(buildJsonObject { put("type", "text"); put("text", text) }) }) }
        else { put("type", "agentMessage"); put("text", text) }
    }, true)
    private val held = listOf(message("t1", "u1", "Where is the Needle?", user = true), message("t1", "a1", "The needle is in the hay."),
        message("t2", "u1", "and the needle again", user = true), message("t2", "a1", "Nothing here."), message("t2", "a2", "A NEEDLE, again."),
        TimelineItem.from("t2", buildJsonObject { put("id", "c1"); put("type", "commandExecution"); put("command", "grep needle") }, true))
        .let { items -> NativeTimeline(items.associateByTo(linkedMapOf()) { it.key }) }
    private val chat = ThreadKey("pc", "store", "chat")

    @Test fun aMessageFoundIsKnownByItsOwnNameThenByItsTurnAndItsWordsThenByItsWordsAlone() {
        fun at(role: String, turn: String? = null, item: String? = null, query: String = "needle") = ConversationJump(chat, role, query, turn, item).find(held)?.key
        // By name: the words need not even be in it, and the same name in another turn is another message.
        assertEquals(message("t2", "a1", "").key, at("assistant", "t2", "a1"))
        assertEquals(message("t1", "a1", "").key, at("assistant", "t1", "a1"))
        assertEquals(message("t1", "a1", "").key, at("assistant", item = "a1"))
        assertEquals("the reader's own message, not the answer of the same name", message("t2", "u1", "").key, at("user", "t2", "u1"))
        assertNull("a command is not a message", at("assistant", "t2", "c1", query = "nothing of the kind"))
        // A runtime that numbers a turn's items otherwise: the last message of that turn that says the words, whatever their case.
        assertEquals(message("t2", "a2", "").key, at("assistant", "t2", "item_7"))
        assertEquals(message("t1", "a1", "").key, at("assistant", "t1"))
        assertEquals(message("t1", "u1", "").key, at("user", "t1", "item_0"))
        assertNull(at("assistant", "t9", "item_7"))
        assertNull("a name alone that is not held says nothing of where", at("assistant", item = "item_7"))
        // Neither turn nor name: the last message of that side that says the words.
        assertEquals(message("t2", "a2", "").key, at("assistant"))
        assertEquals(message("t2", "u1", "").key, at("user"))
        assertNull(at("assistant", query = "thread"))
    }
}
