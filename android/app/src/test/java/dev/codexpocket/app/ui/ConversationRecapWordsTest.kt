package dev.codexpocket.app.ui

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
}
