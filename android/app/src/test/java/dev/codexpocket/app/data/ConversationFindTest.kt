package dev.codexpocket.app.data

import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

/** What a find in the open conversation looks through, the order of what it finds, and which match the reader is at as that changes. */
class ConversationFindTest {
    private fun asked(turn: String, text: String, id: String = "u") = TimelineItem.from(turn, buildJsonObject {
        put("id", id); put("type", "userMessage"); put("content", buildJsonArray { add(buildJsonObject { put("type", "text"); put("text", text) }) })
    }, true)
    private fun said(turn: String, text: String, id: String = "a", commentary: Boolean = false) = TimelineItem.from(turn, buildJsonObject {
        put("id", id); put("type", "agentMessage"); put("text", text); if (commentary) put("phase", "commentary")
    }, true)
    private fun ran(turn: String, command: String, output: String = "") = TimelineItem.from(turn, buildJsonObject {
        put("id", "c"); put("type", "commandExecution"); put("command", command); put("aggregatedOutput", output); put("exitCode", 0); put("status", "completed")
    }, true)
    private fun thought(turn: String, text: String) = TimelineItem.from(turn, buildJsonObject {
        put("id", "r"); put("type", "reasoning"); put("summary", buildJsonArray { add(text) })
    }, true)
    private fun timeline(vararg items: TimelineItem) = items.map { it.turnId }.distinct().let { turns ->
        NativeTimeline(items.associateByTo(linkedMapOf()) { it.key }, completedTurns = turns.toSet(), turns = turns.associateWith { NativeTurnInfo(it, status = "completed") })
    }
    private fun rows(timeline: NativeTimeline, vararg open: String) = expandTaskRows(ConversationPresentation.rows(timeline), open.toSet())
    private fun match(item: TimelineItem, row: String = item.key) = FindMatch(item.key, row)

    @Test fun wordsAreLookedForFromTwoCharactersOnAndWithoutTheSpacesAroundThem() {
        assertNull(ConversationFinds.query(""))
        assertNull(ConversationFinds.query("a"))
        assertNull(ConversationFinds.query("  a  "))
        assertNull("one character, however many code units it takes", ConversationFinds.query("😀"))
        assertEquals("ab", ConversationFinds.query("ab"))
        assertEquals("好的", ConversationFinds.query("好的"))
        assertEquals("😀😀", ConversationFinds.query("😀😀"))
        assertEquals("the space a keyboard puts after a word is not looked for", "two words", ConversationFinds.query(" two words "))
    }

    @Test fun asciiLettersMatchWhateverTheirCaseAndEverythingElseAsWritten() {
        assertTrue(ConversationFinds.says("Run the Gradle build", "gradle"))
        assertTrue(ConversationFinds.says("run the gradle build", "GRADLE B"))
        assertTrue(ConversationFinds.says("部署到 Staging 环境", "staging 环境"))
        assertTrue(ConversationFinds.says("abc", "abc"))
        assertTrue(ConversationFinds.says("xxabc", "abc"))
        assertFalse(ConversationFinds.says("ab", "abc"))
        assertFalse(ConversationFinds.says("", "ab"))
        assertFalse(ConversationFinds.says("gradel", "gradle"))
        // Only ASCII letters are folded: an accented or a full-width letter is itself, and so is punctuation that sits 32 below a letter.
        assertFalse(ConversationFinds.says("ÉCOLE", "école"))
        assertTrue(ConversationFinds.says("École", "École"))
        assertFalse(ConversationFinds.says("ＡＢＣ", "ａｂｃ"))
        assertFalse(ConversationFinds.says("a[0]", "a{0}"))
        assertFalse(ConversationFinds.says("@home", "`home"))
    }

    @Test fun onlyWhatWasAskedAndAnsweredIsLookedThroughInTheOrderOfTheTranscript() {
        val first = asked("t1", "Where is the needle?")
        val command = ran("t1", "grep needle src", "src/a.kt: needle")
        val thinking = thought("t1", "The needle must be in src")
        val answer = said("t1", "The Needle is in src/a.kt")
        val second = asked("t2", "nothing of the sort")
        val other = said("t2", "No NEEDLE here")
        // The turn that ended well is folded round its command; what was asked and its answer keep rows of their own.
        val open = timeline(first, command, thinking, answer, second, other).let { it.copy(activeTurn = "t2", completedTurns = setOf("t1"),
            turns = it.turns + ("t2" to NativeTurnInfo("t2", status = "inProgress"))) }
        val found = ConversationFinds.matches(rows(open), "needle")
        assertEquals(listOf(first.key, answer.key, other.key), found.map { it.item })
        assertEquals("each is shown by a row of its own", found.map { it.item }, found.map { it.row })
        assertTrue(ConversationFinds.searched(first)); assertTrue(ConversationFinds.searched(answer))
        assertFalse(ConversationFinds.searched(command)); assertFalse(ConversationFinds.searched(thinking))
        assertTrue(ConversationFinds.matches(rows(open), "grep").isEmpty())
        assertTrue(ConversationFinds.matches(emptyList(), "needle").isEmpty())
    }

    @Test fun aMessageInsideAFoldIsAtTheFoldUntilItIsOpenedAndThenAtItsOwnRow() {
        val first = asked("t1", "find the needle")
        val note = said("t1", "Looking for the needle", id = "n", commentary = true)
        val command = ran("t1", "grep needle")
        val answer = said("t1", "The needle is found")
        val done = timeline(first, note, command, answer)
        val fold = "process:t1"
        val closed = rows(done)
        assertEquals(listOf(first.key, fold, answer.key), closed.map { it.key })
        assertEquals(listOf(match(first), match(note, fold), match(answer)), ConversationFinds.matches(closed, "needle"))
        assertEquals(fold, ConversationFinds.row(closed, note.key))
        // Opened, the fold still holds its messages; the row inside it is where the message is, in the same place of the order.
        val opened = rows(done, fold)
        assertTrue(opened.any { it.key == note.key })
        assertEquals(listOf(match(first), match(note), match(answer)), ConversationFinds.matches(opened, "needle"))
        assertEquals(note.key, ConversationFinds.row(opened, note.key))
        assertEquals(answer.key, ConversationFinds.row(opened, answer.key))
        // A command is no message, but it has a row all the same: a search may name one.
        assertEquals(fold, ConversationFinds.row(closed, command.key))
        assertNull(ConversationFinds.row(closed, "[\"t9\",\"a\"]"))
    }

    private val keys = listOf("history-control", "r0", "r1", "r2", "r3", "r4", "timeline-end")
    private val a = FindMatch("a", "r0")
    private val b = FindMatch("b", "r2")
    private val c = FindMatch("c", "r2")
    private val d = FindMatch("d", "r4")

    @Test fun aFindBeginsAtTheMatchAtOrAfterWhatIsOnScreenElseAtTheLastOne() {
        val all = listOf(a, b, c, d)
        assertEquals(-1, ConversationFinds.nearest(emptyList(), keys, 0))
        assertEquals(0, ConversationFinds.nearest(all, keys, 0))
        assertEquals("the row on screen is itself a match", 0, ConversationFinds.nearest(all, keys, 1))
        assertEquals(1, ConversationFinds.nearest(all, keys, 2))
        assertEquals("of two in one row, the first", 1, ConversationFinds.nearest(all, keys, 3))
        assertEquals(3, ConversationFinds.nearest(all, keys, 4))
        assertEquals(3, ConversationFinds.nearest(all, keys, 5))
        assertEquals("nothing further down: the nearest above", 3, ConversationFinds.nearest(all, keys, 6))
        assertEquals(1, ConversationFinds.nearest(listOf(a, b), keys, 6))
        // A row the list does not hold yet is not a place to begin at.
        assertEquals(1, ConversationFinds.nearest(listOf(FindMatch("x", "not-there"), d), keys, 0))
    }

    @Test fun otherWordsBeginAtTheNearestMatchAndTheSameWordsKeepTheMessageTheReaderIsAt() {
        var asked = 0
        fun near(at: Int): () -> Int = { asked++; at }
        val begun = ConversationFinds.found(FindResult(), "ne", listOf(a, b, d), near(1))
        assertEquals(FindResult("ne", listOf(a, b, d), 1), begun)
        assertEquals(b, begun.match)
        // An older page was read: the list grew above, and the reader is still at the same message.
        val grown = ConversationFinds.found(begun, "ne", listOf(FindMatch("o1", "p0"), FindMatch("o2", "p1"), a, b, d), near(0))
        assertEquals(3, grown.current); assertEquals(b, grown.match)
        // A fold was opened: the message has another row and is the same message.
        val moved = ConversationFinds.found(grown, "ne", listOf(a, FindMatch("b", "inside"), d), near(0))
        assertEquals(1, moved.current)
        assertEquals("where the reader is was never asked for", 1, asked)
        // The message is gone (taken back, edited): the nearest takes its place.
        assertEquals(1, ConversationFinds.found(moved, "ne", listOf(a, d), near(1)).current)
        // Other words begin anew, even where the same message says them too.
        assertEquals(0, ConversationFinds.found(moved, "nee", listOf(a, b), near(0)).current)
        // Nothing found, then something: it begins at the nearest; and a nearest out of range is held to the list.
        val none = ConversationFinds.found(moved, "zz", emptyList(), near(0))
        assertEquals(FindResult("zz", emptyList(), -1), none)
        assertNull(none.match)
        assertEquals(1, ConversationFinds.found(none, "zz", listOf(a, b), near(7)).current)
        assertEquals(0, ConversationFinds.found(none, "zz", listOf(a, b), near(-1)).current)
    }

    @Test fun theTranscriptMovesForOtherWordsAndForWhatTheReaderAskedForNotForWhatChangesByItself() {
        val at = FindResult("ne", listOf(a, b), 1)
        assertTrue("other words", ConversationFinds.moves(FindResult(), at, asked = false))
        assertTrue(ConversationFinds.moves(at, FindResult("nee", listOf(a, b), 1), asked = false))
        assertFalse("the same words and the same message: a reply being written, a page read", ConversationFinds.moves(at, FindResult("ne", listOf(a, b, d), 1), asked = false))
        assertFalse(ConversationFinds.moves(at, FindResult("ne", listOf(FindMatch("o", "p"), a, b), 2), asked = true))
        // A reply that comes to say the words while the reader watches does not take them anywhere.
        assertFalse(ConversationFinds.moves(FindResult("zz"), FindResult("zz", listOf(d), 0), asked = false))
        // The reader asked to look further back, and there it was.
        assertTrue(ConversationFinds.moves(FindResult("zz"), FindResult("zz", listOf(a), 0), asked = true))
        assertFalse("nothing to go to", ConversationFinds.moves(FindResult(), FindResult("zz"), asked = true))
    }

    @Test fun nextAndPreviousComeRoundAtTheEnds() {
        val three = FindResult("ne", listOf(a, b, d), 0)
        assertEquals(1, ConversationFinds.step(three, forward = true).current)
        assertEquals(2, ConversationFinds.step(three.copy(current = 1), forward = true).current)
        assertEquals("past the last is the first", 0, ConversationFinds.step(three.copy(current = 2), forward = true).current)
        assertEquals("before the first is the last", 2, ConversationFinds.step(three, forward = false).current)
        assertEquals(0, ConversationFinds.step(three.copy(current = 1), forward = false).current)
        assertEquals(0, ConversationFinds.step(three.copy(current = -1), forward = true).current)
        assertEquals(2, ConversationFinds.step(three.copy(current = -1), forward = false).current)
        val one = FindResult("ne", listOf(a), 0)
        assertEquals(one, ConversationFinds.step(one, forward = true)); assertEquals(one, ConversationFinds.step(one, forward = false))
        assertEquals(FindResult("zz"), ConversationFinds.step(FindResult("zz"), forward = true))
        assertEquals("the words and the matches stay", three.copy(current = 1), ConversationFinds.step(three, forward = true))
    }

    @Test fun lookingFurtherBackIsOfferedWhileThereIsMoreAndItsEndIsSaidOnlyToAReaderWhoAsked() {
        assertEquals(FindOlder.Offered, ConversationFinds.older(more = true, reading = false, exhausted = false, asked = false))
        assertEquals(FindOlder.Offered, ConversationFinds.older(more = true, reading = false, exhausted = false, asked = true))
        assertEquals(FindOlder.Reading, ConversationFinds.older(more = true, reading = true, exhausted = false, asked = true))
        assertEquals("a page the conversation reads for its own reasons is not this find's", FindOlder.Offered,
            ConversationFinds.older(more = true, reading = true, exhausted = false, asked = false))
        assertEquals(FindOlder.Exhausted, ConversationFinds.older(more = false, reading = false, exhausted = true, asked = true))
        assertEquals(FindOlder.None, ConversationFinds.older(more = false, reading = false, exhausted = true, asked = false))
        assertEquals("offline, or a conversation that cannot be paged", FindOlder.None, ConversationFinds.older(more = false, reading = false, exhausted = false, asked = true))
    }
}
