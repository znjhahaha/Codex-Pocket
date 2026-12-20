package dev.codexpocket.app.ui

import dev.codexpocket.app.PocketStrings
import dev.codexpocket.app.data.RecapSummary
import dev.codexpocket.app.data.RecapTurn
import org.junit.Assert.assertEquals
import org.junit.Test

/** How an absence is put into words: how long it was, and a line for each kind of thing that happened. */
class ConversationRecapWordsTest {
    private val minute = 60_000L
    private fun summary(files: Int = 0, commands: Int = 0, failed: Int = 0, turns: Int = 0, last: RecapTurn? = null, items: Int = 1) =
        RecapSummary(42 * minute, List(files) { "f$it" }, commands, failed, turns, last, items, listOf("k"))

    @Test fun anAbsenceIsSaidInItsTwoLargestUnits() {
        assertEquals("3 分钟", recapAway(3 * minute))
        assertEquals("42 分钟", recapAway(42 * minute + 59_000))
        assertEquals("1 小时", recapAway(60 * minute))
        assertEquals("2 小时 5 分钟", recapAway(125 * minute))
        assertEquals("1 天", recapAway(24 * 60 * minute + 10 * minute))
        assertEquals("3 天 4 小时", recapAway((3 * 24 + 4) * 60 * minute + 30 * minute))
    }

    @Test fun eachKindOfThingHasItsLineAndAKindThereWasNoneOfIsNotSaid() {
        assertEquals(listOf("运行了 12 条命令，1 条失败", "完成 2 轮，最后一轮仍在进行", "有 1 件事等你处理"),
            recapLines(summary(files = 7, commands = 12, failed = 1, turns = 2, last = RecapTurn.Running), waiting = 1))
        assertEquals(listOf("运行了 3 条命令", "完成 1 轮"), recapLines(summary(commands = 3, turns = 1, last = RecapTurn.Finished), 0))
        assertEquals(listOf("完成 1 轮，最后一轮失败"), recapLines(summary(turns = 1, last = RecapTurn.Failed), 0))
        assertEquals(listOf("完成 2 轮，最后一轮已中断"), recapLines(summary(turns = 2, last = RecapTurn.Interrupted), 0))
        assertEquals(listOf("这一轮仍在进行"), recapLines(summary(last = RecapTurn.Running), 0))
        assertEquals(listOf("这一轮失败了"), recapLines(summary(last = RecapTurn.Failed), 0))
        assertEquals(listOf("这一轮已中断"), recapLines(summary(last = RecapTurn.Interrupted), 0))
        // Files have a line of their own, opened to their paths; with nothing else to say the new rows are counted.
        assertEquals(emptyList<String>(), recapLines(summary(files = 2), 0))
        assertEquals(listOf("新增 3 条记录"), recapLines(summary(items = 3), 0))
    }

    /** The same words as the English catalogue reads them: each count in its own form, and the time away read inside its sentence. */
    @Test fun inEnglishACountTakesItsFormAndTheTimeAwayIsReadInsideTheTitle() {
        PocketStrings.load("en", java.io.File("src/main/assets/strings/en.tsv").readLines().asSequence())
        try {
            fun en(text: String) = PocketStrings.translate(text, "en")
            assertEquals("Away for 42 min", en("你离开的 ${recapAway(42 * minute)}"))
            assertEquals("Away for 1 h", en("你离开的 ${recapAway(60 * minute)}"))
            assertEquals("Away for 2 h 5 min", en("你离开的 ${recapAway(125 * minute)}"))
            assertEquals("Away for 1 day", en("你离开的 ${recapAway(24 * 60 * minute)}"))
            assertEquals("Away for 3 days 4 h", en("你离开的 ${recapAway((3 * 24 + 4) * 60 * minute)}"))
            assertEquals(listOf("12 commands run, 1 failed", "2 turns finished, the last still running", "1 thing needs you"),
                recapLines(summary(files = 7, commands = 12, failed = 1, turns = 2, last = RecapTurn.Running), waiting = 1).map(::en))
            assertEquals(listOf("1 command run", "1 turn finished", "3 things need you"), recapLines(summary(commands = 1, turns = 1, last = RecapTurn.Finished), 3).map(::en))
            assertEquals(listOf("1 turn finished, the last failed"), recapLines(summary(turns = 1, last = RecapTurn.Failed), 0).map(::en))
            assertEquals(listOf("2 turns finished, the last interrupted"), recapLines(summary(turns = 2, last = RecapTurn.Interrupted), 0).map(::en))
            assertEquals(listOf("This turn is still running"), recapLines(summary(last = RecapTurn.Running), 0).map(::en))
            assertEquals(listOf("3 new entries"), recapLines(summary(items = 3), 0).map(::en))
            assertEquals(listOf("1 new entry"), recapLines(summary(items = 1), 0).map(::en))
            assertEquals("1 file changed", en("改了 1 个文件"))
            assertEquals("7 files changed", en("改了 7 个文件"))
        } finally { PocketStrings.load("en", null) }
    }
}
