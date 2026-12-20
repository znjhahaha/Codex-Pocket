package dev.codexpocket.app.data

import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

/** What is counted of a conversation for the reader who was away, and when there is an absence to tell about at all. */
class ConversationRecapTest {
    private val minute = 60_000L
    private fun asked(turn: String, id: String, text: String = "继续") = TimelineItem.from(turn, buildJsonObject {
        put("id", id); put("type", "userMessage"); put("content", buildJsonArray { add(buildJsonObject { put("type", "text"); put("text", text) }) })
    }, true)
    private fun said(turn: String, id: String, text: String = "好了", complete: Boolean = true) =
        TimelineItem.from(turn, buildJsonObject { put("id", id); put("type", "agentMessage"); put("text", text) }, complete)
    private fun ran(turn: String, id: String, exit: Int? = 0, complete: Boolean = true, stopped: Boolean = false) = TimelineItem.from(turn, buildJsonObject {
        put("id", id); put("type", "commandExecution"); put("command", "npm test"); exit?.let { put("exitCode", it) }
        if (stopped) put("pocketStopped", true)
    }, complete)
    private fun edit(turn: String, id: String, vararg paths: String, status: String = "completed", complete: Boolean = true) = TimelineItem.from(turn, buildJsonObject {
        put("id", id); put("type", "fileChange"); put("status", status)
        put("changes", buildJsonArray { paths.forEach { add(buildJsonObject { put("path", it); put("diff", "+a") }) } })
    }, complete)
    private fun timeline(vararg items: TimelineItem, active: String? = null, ended: Map<String, String> = emptyMap(), began: Map<String, Long> = emptyMap()) =
        NativeTimeline(items.associateByTo(linkedMapOf()) { it.key }, activeTurn = active, completedTurns = ended.keys,
            turns = (ended.keys + began.keys + listOfNotNull(active)).associateWith { NativeTurnInfo(it, status = ended[it] ?: "inProgress", startedAtMs = began[it]) })
    private fun away(from: NativeTimeline, minutes: Long = 42, until: String? = null) =
        RecapSpan(checkNotNull(ConversationRecaps.mark(from)), 1_000, 1_000 + minutes * minute, until)

    private val seen = arrayOf(asked("t1", "u1"), ran("t1", "c1"), said("t1", "a1"))
    private val left = timeline(*seen, ended = mapOf("t1" to "completed"))

    @Test fun whatIsOnRecordIsTheLastItemItsTurnAndItsPlaceInIt() {
        assertNull(ConversationRecaps.mark(NativeTimeline()))
        assertEquals(RecapMark(seen[2].key, "t1", 3, true), ConversationRecaps.mark(left))
        val writing = timeline(*seen, asked("t2", "u2"), said("t2", "a2", complete = false), active = "t2", ended = mapOf("t1" to "completed"))
        assertEquals(RecapMark(said("t2", "a2").key, "t2", 2, false), ConversationRecaps.mark(writing))
        // A message the phone has only just put there for its own send is not on record yet.
        val sending = asked("t2", "pending").let { it.copy(raw = JsonObject(it.raw + ("_pocketOptimistic" to JsonPrimitive(true)))) }
        assertEquals(seen[2].key, ConversationRecaps.mark(timeline(*seen, sending))?.item)
    }

    @Test fun anAbsenceIsToldAboutOnlyAfterThreeMinutesAndNeverForAFirstLook() {
        val mark = ConversationRecaps.mark(left)
        assertNull("never looked at", ConversationRecaps.arrive(null, 10 * minute))
        assertNull("looked at before anything was read", ConversationRecaps.arrive(RecapRecord(0), 10 * minute))
        assertNull("a short absence", ConversationRecaps.arrive(RecapRecord(0, mark), 3 * minute - 1))
        assertEquals(RecapSpan(mark!!, 0, 3 * minute), ConversationRecaps.arrive(RecapRecord(0, mark), 3 * minute))
        // A clock put back is no absence.
        assertNull(ConversationRecaps.arrive(RecapRecord(10 * minute, mark), 0))
        // The reader who sits in the conversation is looked at all along: the record is seconds old whenever it is asked.
        assertNull(ConversationRecaps.arrive(RecapRecord(60 * minute - 15_000, mark), 60 * minute))
    }

    @Test fun anAbsenceNeitherReadNorPutAwayIsStillToldAndReachesToNowAfterAnotherOne() {
        val told = RecapSpan(ConversationRecaps.mark(left)!!, 0, 5 * minute, until = "end")
        val later = ConversationRecaps.mark(timeline(*seen, asked("t2", "u2")))
        // Back within moments: the same absence, closed where it was.
        assertEquals(told, ConversationRecaps.arrive(RecapRecord(6 * minute, later, told), 6 * minute + 20_000))
        // Away again: it begins where it began and is read to its end anew.
        assertEquals(told.copy(back = 30 * minute, until = null), ConversationRecaps.arrive(RecapRecord(6 * minute, later, told), 30 * minute))
        // Put away, the next absence begins at what was on record when the reader last left.
        assertEquals(RecapSpan(later!!, 6 * minute, 30 * minute), ConversationRecaps.arrive(RecapRecord(6 * minute, later), 30 * minute))
    }

    @Test fun aSpanAcrossSeveralTurnsCountsFilesOnceCommandsFailuresAndTurns() {
        val now = timeline(*seen,
            asked("t2", "u2"), edit("t2", "e1", "src/a.kt", "src/b.kt"), ran("t2", "c2"), ran("t2", "c3", exit = 2), said("t2", "a2"),
            asked("t3", "u3"), edit("t3", "e2", "src\\a.kt", "README.md"), ran("t3", "c4", exit = 1), ran("t3", "c5"), said("t3", "a3"),
            ended = mapOf("t1" to "completed", "t2" to "completed", "t3" to "completed"))
        val summary = ConversationRecaps.summary(now, away(left))!!
        assertEquals(42 * minute, summary.awayMillis)
        assertEquals(listOf("src/a.kt", "src/b.kt", "README.md"), summary.files)
        assertEquals(4, summary.commands); assertEquals(2, summary.failed)
        assertEquals(2, summary.turns); assertEquals(RecapTurn.Finished, summary.last)
        assertEquals(asked("t2", "u2").key, summary.unseen.first())
        assertEquals(10, summary.items)
    }

    @Test fun editsRefusedOrUnfinishedAndCommandsStillRunningOrStoppedByTheReaderAreNotCounted() {
        val now = timeline(*seen, asked("t2", "u2"), edit("t2", "e1", "kept.kt"), edit("t2", "e2", "refused.kt", status = "declined"),
            edit("t2", "e3", "half.kt", complete = false), ran("t2", "c2", exit = null, complete = false), ran("t2", "c3", exit = 137, stopped = true),
            said("t2", "a2"), ended = mapOf("t1" to "completed", "t2" to "completed"))
        val summary = ConversationRecaps.summary(now, away(left))!!
        assertEquals(listOf("kept.kt"), summary.files)
        assertEquals("a command that ended is counted, one still running is not", 1, summary.commands)
        assertEquals("a terminal the reader stopped did not fail", 0, summary.failed)
    }

    @Test fun theLastTurnIsSaidAsItStands() {
        fun last(status: String?, active: String? = null) = ConversationRecaps.summary(timeline(*seen, asked("t2", "u2"), said("t2", "a2"),
            asked("t3", "u3"), ran("t3", "c3"), active = active,
            ended = listOfNotNull("t1" to "completed", "t2" to "completed", status?.let { "t3" to it }).toMap()), away(left))!!
        assertEquals(1 to RecapTurn.Running, last(null, active = "t3").let { it.turns to it.last })
        assertEquals(1 to RecapTurn.Failed, last("failed").let { it.turns to it.last })
        assertEquals(1 to RecapTurn.Interrupted, last("interrupted").let { it.turns to it.last })
        assertEquals(2 to RecapTurn.Finished, last("completed").let { it.turns to it.last })
    }

    @Test fun aTurnLeftRunningIsTakenUpWhereItWasAndAnAnswerLeftHalfWrittenIsReadAgain() {
        val writing = timeline(*seen, asked("t2", "u2"), ran("t2", "c2"), said("t2", "a2", "正在", complete = false), active = "t2", ended = mapOf("t1" to "completed"))
        val now = timeline(*seen, asked("t2", "u2"), ran("t2", "c2"), said("t2", "a2", "正在改，改完了"), ran("t2", "c3", exit = 1),
            ended = mapOf("t1" to "completed", "t2" to "completed"))
        val summary = ConversationRecaps.summary(now, away(writing))!!
        assertEquals(listOf(said("t2", "a2").key, ran("t2", "c3").key), summary.unseen)
        assertEquals(1, summary.commands); assertEquals(1, summary.failed); assertEquals(1, summary.turns)
        // Still being written and nothing else: nothing has come to an end, so there is nothing to tell yet.
        assertNull(ConversationRecaps.summary(writing, away(writing)))
    }

    @Test fun nothingNewIsNothingToTell() {
        assertNull(ConversationRecaps.summary(left, away(left)))
        assertNull(ConversationRecaps.settled(left, away(left)))
        // A thought that left no row, or a reply of nothing but white space, is not something that happened.
        val thought = TimelineItem.from("t2", buildJsonObject { put("id", "r"); put("type", "reasoning"); put("summary", buildJsonArray { add("想了想") }) }, true)
        assertNull(ConversationRecaps.summary(timeline(*seen, thought, said("t2", "blank", " ")), away(left)))
    }

    @Test fun onceTheConversationHasBeenReadAgainWhatComesLaterIsNotPartOfTheAbsence() {
        val back = timeline(*seen, asked("t2", "u2"), ran("t2", "c2"), said("t2", "a2"), ended = mapOf("t1" to "completed", "t2" to "completed"))
        val closed = ConversationRecaps.settled(back, away(left))!!
        assertEquals(said("t2", "a2").key, closed.until)
        // The reader asks for more and watches it run: none of that is told as if they had been away for it.
        val watched = timeline(*seen, asked("t2", "u2"), ran("t2", "c2"), said("t2", "a2"), asked("t3", "u3"), ran("t3", "c3", exit = 1), edit("t3", "e", "x.kt"),
            active = "t3", ended = mapOf("t1" to "completed", "t2" to "completed"))
        val summary = ConversationRecaps.summary(watched, closed)!!
        assertEquals(1, summary.commands); assertEquals(0, summary.failed); assertEquals(emptyList<String>(), summary.files)
        assertEquals(1 to RecapTurn.Finished, summary.turns to summary.last)
        // With nothing in it when it was closed, an absence is over: what is watched afterwards never opens it again.
        assertNull(ConversationRecaps.settled(left, away(left))?.let { ConversationRecaps.summary(watched, it) })
    }

    @Test fun aConversationReadAgainUnderOtherItemNamesIsTakenUpByTurnAndPlace() {
        // Read back from Codex's history, items are numbered by position; the turn and how far into it the reader was still hold.
        fun renamed(item: TimelineItem, id: String) = item.copy(itemId = id)
        val again = timeline(renamed(seen[0], "item-1"), renamed(seen[1], "item-2"), renamed(seen[2], "item-3"),
            renamed(asked("t2", "u2"), "item-4"), renamed(ran("t2", "c2", exit = 3), "item-5"), ended = mapOf("t1" to "completed", "t2" to "completed"))
        val summary = ConversationRecaps.summary(again, away(left))!!
        assertEquals(listOf(renamed(asked("t2", "u2"), "item-4").key, renamed(ran("t2", "c2"), "item-5").key), summary.unseen)
        assertEquals(1, summary.failed)
        // Left in the middle of a turn, the rest of that turn is what is new.
        val middle = timeline(seen[0], seen[1], active = "t1")
        val rest = ConversationRecaps.summary(timeline(renamed(seen[0], "item-1"), renamed(seen[1], "item-2"), renamed(seen[2], "item-3"),
            ended = mapOf("t1" to "completed")), away(middle))!!
        assertEquals(listOf(renamed(seen[2], "item-3").key), rest.unseen)
    }

    @Test fun whenTheTurnLeftAtIsNoLongerReadOnlyTurnsBegunSinceAreNew() {
        val newer = arrayOf(asked("t8", "u8"), ran("t8", "c8"), said("t8", "a8"))
        val span = away(left)
        val since = timeline(*newer, ended = mapOf("t8" to "completed"), began = mapOf("t8" to span.left + 5_000))
        assertEquals(3, ConversationRecaps.summary(since, span)!!.items)
        // Begun before the reader left, or with no time of its own: it cannot be said to be new, and nothing is told.
        assertNull(ConversationRecaps.summary(timeline(*newer, ended = mapOf("t8" to "completed"), began = mapOf("t8" to span.left - 5_000)), span))
        assertNull(ConversationRecaps.summary(timeline(*newer, ended = mapOf("t8" to "completed")), span))
    }

    @Test fun aTurnThatKeptNoRecordOfItsEditsIsCountedByItsDiff() {
        val diff = TimelineItem("t2", "event:1", "turn/diff/updated", raw = buildJsonObject { put("params", buildJsonObject {
            put("diff", "diff --git a/site/index.html b/site/index.html\n--- a/site/index.html\n+++ b/site/index.html\n@@ -1 +1 @@\n-a\n+b\n") }) }, complete = true)
        val now = timeline(*seen, asked("t2", "u2"), diff, said("t2", "a2"), ended = mapOf("t1" to "completed", "t2" to "completed"))
        assertEquals(listOf("site/index.html"), ConversationRecaps.summary(now, away(left))!!.files)
        // The diff is of the whole turn: for a turn the reader saw the beginning of, only the edits recorded since count.
        val begun = timeline(*seen, asked("t2", "u2"), active = "t2", ended = mapOf("t1" to "completed"))
        assertEquals(emptyList<String>(), ConversationRecaps.summary(now, away(begun))!!.files)
    }

    @Test fun readingIsTakenUpAtTheRowHoldingTheFirstItemNotSeen() {
        val now = timeline(*seen, asked("t2", "u2"), ran("t2", "c2"), said("t2", "a2"), ended = mapOf("t1" to "completed", "t2" to "completed"))
        val summary = ConversationRecaps.summary(now, away(timeline(*seen, asked("t2", "u2"), active = "t2", ended = mapOf("t1" to "completed"))))!!
        val folded = ConversationPresentation.rows(now)
        // The first item not seen is inside the turn's fold: the fold is the place, shut.
        val fold = folded.single { it.kind == TranscriptKind.Process && it.items.any { item -> item.key == ran("t2", "c2").key } }
        assertEquals(fold.key, ConversationRecaps.row(folded, summary))
        // Open, the row inside it is.
        val opened = expandTaskRows(folded, setOf(fold.key))
        assertEquals("activity:" + ran("t2", "c2").key, ConversationRecaps.row(opened, summary))
        assertNull(ConversationRecaps.row(ConversationPresentation.rows(left), summary))
    }

    @Test fun whatIsKeptIsReadBackAsItWasWritten() {
        val record = RecapRecord(5 * minute, ConversationRecaps.mark(left), RecapSpan(RecapMark("[\"t0\",\"x\"]", "t0", 2, false), 1, 2, "[\"t1\",\"a1\"]"))
        assertEquals(record, RecapRecord.read(record.json().toString()))
        assertEquals(RecapRecord(7), RecapRecord.read(RecapRecord(7).json().toString()))
        assertNull(RecapRecord.read("not json"))
    }
}
