package dev.codexpocket.app.data

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import dev.codexpocket.app.ui.*
import org.junit.Assert.*
import org.junit.Test

class StashTextTest {
    @Test fun markersReferencesAndImagesAreFound() {
        val text = "做 [Stash #12] 和 [Stash #3]，见 [[登录问题]] 与 #7，项目 @codex2 ![图](12/a.png) 邮箱 a@b.c"
        assertEquals(setOf(12, 3), StashText.markers(text))
        assertEquals(listOf("登录问题"), StashText.noteLinks(text))
        assertEquals(listOf(7), StashText.idLinks(text))
        assertEquals(listOf("codex2"), StashText.projectMentions(text))
        assertEquals(listOf("12/a.png"), StashText.imagePaths(text))
    }

    @Test fun imageCheckCountsEachMarker() {
        val two = "![a](1/a.png) ![a](1/a.png)"
        assertTrue(StashText.keepsImages(two, "x $two"))
        assertFalse(StashText.keepsImages(two, "![a](1/a.png)"))
        assertTrue(StashText.keepsImages("无图", "仍然无图"))
    }

    @Test fun polishLengthLimitMatchesTheRule() {
        assertTrue(StashText.polishAcceptable("a".repeat(100), "a".repeat(190)))
        assertFalse(StashText.polishAcceptable("a".repeat(100), "a".repeat(191)))
    }

    @Test fun handoffNamesTheNoteAndItsWordsGoAlongWhenSent() {
        val note = StashNote(5, title = "首屏慢", body = "看截图 ![s](5/s.png)\n\n要快")
        val draft = StashText.handoff(note, worktree = true)
        assertEquals("[Stash #5] 请在一个新的 git worktree 里实施这条需求。完成后用一两句话说明做了什么。", draft)
        assertEquals("[Stash #5]", StashText.reference(note))
        val wire = StashText.wire(draft) { id -> note.takeIf { it.id == id } }
        val named = "[Stash #5] 首屏慢 请在一个新的 git worktree 里实施这条需求。完成后用一两句话说明做了什么。"
        assertTrue("The title follows the marker, so the conversation reads well in a list", wire.startsWith("$named\n\n"))
        assertTrue(wire.endsWith("灵感 #5：首屏慢\n> 看截图 [图片]\n> \n> 要快"))
        assertFalse(wire.contains("5/s.png"))
        assertEquals(setOf(5), StashText.markers(wire))
        assertEquals("A note goes along once", wire, StashText.wire(wire) { note })
        val sent = StashText.sent(wire)
        assertEquals(named, sent.text)
        assertEquals(mapOf(5 to StashAttached("首屏慢", "看截图 [图片]\n\n要快")), sent.notes)
        assertEquals("Shown, marker and title are one token", StashToken(0, 14, 5), StashText.tokens(sent.text) { sent.notes[it]?.title }.single())
    }

    @Test fun onlyNotesTheMessageNamesAreTakenOffItsEnd() {
        val own = "说明\n\n灵感 #9：不是引用\n> 自己写的"
        assertEquals(StashSentText(own, emptyMap()), StashText.sent(own))
        assertEquals(own, StashText.wire(own) { StashNote(9, title = "别的") })
        assertEquals("[Stash #7] 做", StashText.wire("[Stash #7] 做") { null })
        val notes = listOf(StashNote(1, title = "甲", body = "一"), StashNote(2, body = "乙\n二"))
        val draft = "[Stash #1] 和 [Stash #2] 一起做"
        val wire = StashText.wire(draft) { id -> notes.firstOrNull { it.id == id } }
        val sent = StashText.sent(wire)
        assertEquals("[Stash #1] 甲 和 [Stash #2] 乙 一起做", sent.text)
        assertEquals(listOf(StashAttached("甲", "一"), StashAttached("乙", "乙\n二")), listOf(sent.notes[1], sent.notes[2]))
    }

    @Test fun aTokenStandsForTheTitleOlderMessagesWroteOut() {
        val text = "[Stash #5] 首屏慢\n\n要快，另见 [Stash #6]"
        assertEquals(listOf(StashToken(0, 14, 5), StashToken(text.length - 10, text.length, 6)),
            StashText.tokens(text) { id -> "首屏慢".takeIf { id == 5 } })
        assertEquals(StashToken(0, 10, 5), StashText.tokens(text) { null }.first())
    }

    @Test fun previewAndTitleSkipMarkdown() {
        assertEquals("修复登录", StashText.firstLine("\n## 修复登录\n细节"))
        assertEquals("细节 [图片]", StashText.preview("## 修复登录\n细节 ![x](1/x.png)", skipFirst = true))
        assertEquals("无标题", StashNote(1).displayTitle)
    }

    @Test fun linePrefixTogglesEverySelectedLine() {
        val value = TextFieldValue("一\n二\n三", TextRange(0, 3))
        val listed = stashLinePrefix(value, "- ")
        assertEquals("- 一\n- 二\n三", listed.text)
        assertEquals("一\n二\n三", stashLinePrefix(listed.copy(selection = TextRange(0, 7)), "- ").text)
        assertEquals("- [ ] 三", stashLinePrefix(TextFieldValue("三", TextRange(1)), "- [ ] ").text)
    }

    @Test fun wrapAndInsertKeepTheCaretSensible() {
        val bold = stashWrap(TextFieldValue("修复登录", TextRange(2, 4)), "**")
        assertEquals("修复**登录**", bold.text)
        val image = stashInsert(TextFieldValue("前文", TextRange(2)), "![a](1/a.png)", block = true)
        assertEquals("前文\n![a](1/a.png)\n", image.text)
        assertEquals(image.text.length, image.selection.start)
        assertEquals("前文\n", stashRemoveImage(image, "1/a.png").text)
    }

    @Test fun triggersFindNoteLinksAndProjects() {
        assertEquals('[' to 2, stashTrigger(TextFieldValue("见 [[登", TextRange(5))))
        assertNull(stashTrigger(TextFieldValue("见 [[登录]] ", TextRange(9))))
        assertEquals('@' to 3, stashTrigger(TextFieldValue("项目 @co", TextRange(6))))
        assertNull("an e-mail address is not a project", stashTrigger(TextFieldValue("a@b", TextRange(3))))
    }

    @Test fun markdownStylingNeverChangesTheText() {
        val source = "## 标题\n- [ ] 任务\n- [x] 完成\n> 引用\n**粗** `代码` [[链接]] #3\n```\ncode\n```\n![a](1/a.png)"
        val styled = StashMarkdownStyle(Color.Gray, Color.Blue, Color.LightGray).filter(AnnotatedString(source))
        assertEquals(source, styled.text.text)
        assertEquals(7, styled.offsetMapping.originalToTransformed(7))
    }

    @Test fun composerOffersMatchingOpenNotesAsReferences() {
        val trigger = composerTrigger("看 @登录", 5)!!
        val state = ComposerSuggestionsState(trigger = trigger, online = true, stash = listOf(
            StashNote(1, title = "登录失败", body = "细节"), StashNote(2, title = "登录已修", status = StashStatus.Done), StashNote(3, title = "别的")))
        val stash = composerSuggestionGroups(trigger, state).single { it.group == ComposerSuggestionGroup.Stash }.candidates
        assertEquals(listOf("stash:1"), stash.map { it.key })
        assertEquals("[Stash #1]", stash.single().token)
    }

    @Test fun toDosAreTheTaskLinesOfANoteAndTickingChangesOnlyTheBox() {
        val body = "周末\n- [ ] 买牛奶\n  * [x] 取快递\n- [ ]\n```\n- [ ] 这是代码\n```\n+ [X] 交电费\n- 普通列表"
        assertEquals(listOf(StashTask(1, "买牛奶", false), StashTask(2, "取快递", true), StashTask(7, "交电费", true)), StashText.tasks(body))
        val ticked = StashText.toggleTask(body, 1)
        assertEquals(body.replace("- [ ] 买牛奶", "- [x] 买牛奶"), ticked)
        assertEquals(body, StashText.toggleTask(ticked, 1))
        assertEquals("  * [ ] 取快递", StashText.toggleTask(body, 2).split('\n')[2])
        assertEquals("A line that is not a to-do is left alone", body, StashText.toggleTask(body, 0))
        assertEquals(body, StashText.toggleTask(body, 5))
        assertEquals(body, StashText.toggleTask(body, 99))
        assertEquals("周末\n- [ ]\n```\n- [ ] 这是代码\n```\n- 普通列表", StashText.prose(body))
        assertFalse(StashText.onlyTasks(body))
        assertTrue(StashText.onlyTasks("- [ ] 一\n\n- [x] 二\n"))
        assertFalse(StashText.onlyTasks("没有待办"))
    }

    @Test fun theQuickLineBecomesToDosLineByLine() {
        assertEquals("- [ ] 买牛奶\n- [ ] 取快递\n- [x] 已做", StashText.todo(" 买牛奶 \n\n- 取快递\n- [x] 已做"))
        assertEquals("- [ ] 订机票", StashText.todo("[] 订机票"))
        assertEquals("- [ ] 订机票\n随手一句", StashText.quick("【】订机票\n随手一句", todo = false))
        assertEquals("- [ ] 订机票", StashText.quick("[ ] 订机票", todo = false))
        assertEquals("Brackets alone are not a to-do", "[]", StashText.quick("[]", todo = false))
        assertEquals("- [ ] 一\n- [ ] 二", StashText.quick("一\n二", todo = true))
    }

    @Test fun aListOfToDosIsFinishedWithItsLastOneAndOpenAgainWhenOneIsNot() {
        val list = StashNote(4, body = "- [ ] 一\n- [x] 二")
        val done = list.withTaskToggled(0)
        assertEquals(StashStatus.Done, done.status)
        assertEquals("- [x] 一\n- [x] 二", done.body)
        val reopened = done.withTaskToggled(1)
        assertEquals(StashStatus.Collect, reopened.status)
        val mixed = StashNote(5, body = "想法\n- [ ] 一", status = StashStatus.Doing).withTaskToggled(1)
        assertEquals("A note with words of its own is finished by its owner", StashStatus.Doing, mixed.status)
        assertEquals("想法\n- [x] 一", mixed.body)
        assertSame(list, list.withTaskToggled(7))
    }

    @Test fun aPreviewShowsAToDoAsItsBoxAndWords() {
        assertEquals("☐ 买牛奶 ☑ 取快递 说明", StashText.preview("- [ ] 买牛奶\n- [x] 取快递\n> 说明", skipFirst = false))
        assertEquals("买牛奶", StashText.firstLine("- [ ] 买牛奶"))
        assertEquals("取快递", StashText.firstLine("- [X] 取快递"))
    }

    private fun typed(before: String, key: String = "\n"): TextFieldValue {
        val previous = TextFieldValue(before, TextRange(before.length))
        return stashContinueList(previous, TextFieldValue(before + key, TextRange(before.length + key.length)))
    }

    @Test fun enterGoesOnWithAListAndEndsItOnAnEmptyItem() {
        assertEquals(TextFieldValue("- [ ] 买牛奶\n- [ ] ", TextRange(16)), typed("- [ ] 买牛奶"))
        assertEquals("A ticked line is followed by an open one", "- [x] 买牛奶\n- [ ] ", typed("- [x] 买牛奶").text)
        assertEquals("  * 一\n  * ", typed("  * 一").text)
        assertEquals("9. 九\n10. ", typed("9. 九").text)
        assertEquals(TextFieldValue("- [ ] 一\n", TextRange(8)), typed("- [ ] 一\n- [ ] "))
        assertEquals("", typed("- ").text)
        assertEquals("Ordinary lines are left alone", "一句话\n", typed("一句话").text)
        assertEquals("Only a new line continues a list", "- [ ] 一x", typed("- [ ] 一", "x").text)
        // In the middle of an item, what follows the caret becomes the next item.
        val split = stashContinueList(TextFieldValue("- [ ] 甲乙", TextRange(7)), TextFieldValue("- [ ] 甲\n乙", TextRange(8)))
        assertEquals(TextFieldValue("- [ ] 甲\n- [ ] 乙", TextRange(14)), split)
        // A paste that happens to end in a new line is not typing one.
        val pasted = TextFieldValue("- [ ] 一\n二\n", TextRange(10))
        assertSame(pasted, stashContinueList(TextFieldValue("- [ ] 一", TextRange(7)), pasted))
    }

    @Test fun aTapOnTheBoxOfAToDoIsFoundByItsPlaceInTheText() {
        val text = "标题\n- [ ] 买牛奶\n  - [x] 取快递\n- [ ]\n普通"
        assertNull(stashTaskBoxAt(text, 1))
        (3..8).forEach { assertEquals("offset $it", 1, stashTaskBoxAt(text, it)) }
        assertNull("The words of a to-do are text to edit", stashTaskBoxAt(text, 9))
        assertEquals(2, stashTaskBoxAt(text, 16))
        assertNull("A box with nothing to do is not a to-do", stashTaskBoxAt(text, 25))
        assertNull(stashTaskBoxAt(text, text.length))
        assertNull(stashTaskBoxAt(text, -1))
    }

    @Test fun aTagBeingWrittenIsTheWordAfterTheLastHash() {
        assertEquals("想", stashTagBeingWritten("新点子 #想"))
        assertEquals("", stashTagBeingWritten("#"))
        assertNull(stashTagBeingWritten("新点子 #想法 "))
        assertNull(stashTagBeingWritten("网址 a.com/x#frag"))
        assertNull(stashTagBeingWritten("没有标签"))
    }

    @Test fun picturesAndFilesStayWhatTheyAreAmongToDos() {
        assertEquals("- [ ] 买牛奶\n![图](3/a.png)\n[清单.pdf](3/b.pdf)", StashText.todo("买牛奶\n![图](3/a.png)\n[清单.pdf](3/b.pdf)"))
    }

    @Test fun theWidgetShowsAListOfToDosAsTheNextOneToDo() {
        assertEquals("☐ 取快递", dev.codexpocket.app.StashInboxWidgetProvider.label(StashNote(1, body = "- [x] 买牛奶\n- [ ] 取快递")))
        assertEquals("想法", dev.codexpocket.app.StashInboxWidgetProvider.label(StashNote(2, body = "想法\n- [ ] 取快递")))
        assertEquals("采购", dev.codexpocket.app.StashInboxWidgetProvider.label(StashNote(3, title = "采购", body = "- [ ] 取快递")))
        assertEquals(3, stashOpenTasks(listOf(StashNote(1, body = "- [ ] 一\n- [x] 二\n- [ ] 三"), StashNote(2, body = "- [ ] 四"),
            StashNote(3, body = "- [ ] 五", status = StashStatus.Done))))
    }

    @Test fun aNoteIsCutIntoWordsAndTheThingsItKeeps() {
        val body = "开头\n![图](3/a.png)\n中间\n- [ ] 事\n[录音 0:12](3/b.m4a)\n[清单.pdf](3/c.pdf)"
        val blocks = StashText.blocks(body)
        assertEquals(listOf("开头", "![图](3/a.png)", "中间\n- [ ] 事", "[录音 0:12](3/b.m4a)", "[清单.pdf](3/c.pdf)", ""), blocks.map { body.substring(it.start, it.end) })
        assertEquals(listOf(StashAttachmentKind.Image, StashAttachmentKind.Audio, StashAttachmentKind.File), blocks.filterIsInstance<StashPlaced>().map { it.attachment.kind })
        assertEquals("录音 0:12", (blocks[3] as StashPlaced).attachment.label)
        assertTrue("There is room to write after the last thing kept", (blocks.last() as StashWords).virtual)
        // Words written into that room become the note's last lines; nothing written leaves the note as it was.
        assertEquals(body to body.length, StashText.replaceWords(body, blocks.last() as StashWords, ""))
        assertEquals("$body\n结尾" to body.length + 1, StashText.replaceWords(body, blocks.last() as StashWords, "结尾"))
        assertEquals(body.replace("中间\n- [ ] 事", "改了") to 17, StashText.replaceWords(body, blocks[2] as StashWords, "改了"))
        // A note that begins with a picture still has somewhere to write above it.
        val leading = StashText.blocks("![图](3/a.png)\n说明")
        assertEquals(StashWords(0, 0, virtual = true), leading.first())
        assertEquals("上面\n![图](3/a.png)\n说明" to 0, StashText.replaceWords("![图](3/a.png)\n说明", leading.first() as StashWords, "上面"))
        assertEquals(listOf(StashWords(0, 0)), StashText.blocks(""))
        // A picture inside a line, a link to somewhere else and a line of code are words.
        assertEquals(1, StashText.blocks("看 ![图](3/a.png) 这里\n[网站](https://a.b)\n```\n![图](3/a.png)\n```").size)
        // Taking a thing out takes its line with it.
        assertEquals("开头\n中间\n- [ ] 事\n[录音 0:12](3/b.m4a)\n[清单.pdf](3/c.pdf)", StashText.withoutBlock(body, blocks[1] as StashPlaced))
        assertEquals(body.removeSuffix("\n[清单.pdf](3/c.pdf)"), StashText.withoutBlock(body, blocks[4] as StashPlaced))
        assertEquals("", StashText.withoutBlock("![图](3/a.png)", StashText.blocks("![图](3/a.png)")[1] as StashPlaced))
        assertEquals(listOf("3/a.png", "3/b.m4a", "3/c.pdf"), StashText.attachments(body).map { it.path })
    }

    @Test fun aListReadsWithoutPathsEmptyBoxesOrTimes() {
        val body = "- [x] 你见开始\n![1000000886.png](6/6bcead0b.png)\n- [x] KKK化i\n- [ ] "
        assertEquals("", StashText.preview(StashText.prose(body), skipFirst = false, pictures = false))
        assertEquals("[图片]", StashText.preview(StashText.prose(body), skipFirst = false))
        assertTrue("Pictures and an empty box beside to-dos do not make it more than a list", StashText.onlyTasks(body))
        assertEquals("录音 0:12 想法", StashText.preview("[录音 0:12](3/b.m4a)\n想法", skipFirst = false))
        assertEquals("买牛奶", StashText.firstLine("- [ ] 买牛奶 ⏰ 2026-12-01 09:00"))
        assertEquals("☐ 买牛奶", StashText.preview("- [ ] 买牛奶 ⏰ 2026-12-01 09:00", skipFirst = false))
        assertEquals("采购\n☐ 买牛奶\n  ☑ 取快递\n清单.pdf\n说明", StashText.plain(StashNote(1, title = "采购",
            body = "- [ ] 买牛奶 ⏰ 2026-12-01 09:00\n  - [x] 取快递\n![图](1/a.png)\n[清单.pdf](1/c.pdf)\n- [ ] \n说明")))
        assertEquals("想法\n- [ ] 二", StashText.withoutDone("想法\n- [x] 一\n- [ ] 二\n- [X] 三"))
    }

    @Test fun aToDoCarriesTheTimeItIsToBeBroughtUp() {
        val at = java.time.LocalDateTime.of(2026, 12, 1, 9, 0)
        val body = "周末\n- [ ] 买牛奶\n- [x] 取快递 ⏰ 2026-12-02 18:30"
        val set = StashText.remind(body, 1, at)
        assertEquals("周末\n- [ ] 买牛奶 ⏰ 2026-12-01 09:00\n- [x] 取快递 ⏰ 2026-12-02 18:30", set)
        assertEquals(listOf(StashTask(1, "买牛奶", false, at), StashTask(2, "取快递", true, java.time.LocalDateTime.of(2026, 12, 2, 18, 30))), StashText.tasks(set))
        assertEquals("Setting it again replaces it", set.replace("09:00", "10:05"), StashText.remind(set, 1, at.withHour(10).withMinute(5)))
        assertEquals(body, StashText.remind(set, 1, null))
        assertEquals("A line that is not a to-do is left alone", body, StashText.remind(body, 0, at))
        assertEquals("Ticking keeps the time where it is", set.replace("- [ ] 买", "- [x] 买"), StashText.toggleTask(set, 1))
        // Only what is still open is brought up: a to-do not yet done, in a note not yet finished.
        val zone = java.time.ZoneId.of("Asia/Shanghai")
        val whole = at.plusDays(3).atZone(zone).toInstant().toEpochMilli()
        val notes = listOf(StashNote(1, body = set, remind = whole), StashNote(2, body = "- [ ] 别的 ⏰ 2026-11-30 08:00", status = StashStatus.Done))
        val reminders = StashRemind.all(notes, zone)
        assertEquals(listOf(StashReminder(1, 1, "买牛奶", at.atZone(zone).toInstant().toEpochMilli()), StashReminder(1, null, "周末", whole)), reminders)
        // "完成" ticks it wherever its line has moved to; "一小时后" moves the time on.
        val moved = StashNote(1, body = "新加一行\n$set")
        assertEquals("新加一行\n" + set.replace("- [ ] 买", "- [x] 买"), StashRemind.settle(moved, 1, "买牛奶", later = false, now = 0, zone = zone).body)
        val now = at.atZone(zone).toInstant().toEpochMilli()
        assertEquals("新加一行\n" + set.replace("09:00", "10:00"), StashRemind.settle(moved, 1, "买牛奶", later = true, now = now, zone = zone).body)
        assertEquals(StashStatus.Done, StashRemind.settle(StashNote(3, body = "想法", remind = 5), null, "想法", later = false, now = now).status)
        assertEquals(now + 3_600_000, StashRemind.settle(StashNote(3, body = "想法", remind = 5), null, "想法", later = true, now = now).remind)
        assertEquals(StashNote(4, body = "想法", remind = whole), StashFile.decode(StashFile.encode(StashNote(4, body = "想法", remind = whole)), 4))
    }

    @Test fun timesAreOfferedAndSaidTheWayTheyAreSpoken() {
        val now = java.time.LocalDateTime.of(2026, 11, 30, 15, 20)   // a Monday
        assertEquals(listOf("1 小时后", "今晚 20:00", "明天 9:00", "后天 9:00", "下周一 9:00"), StashRemind.choices(now).map { it.label })
        assertEquals(java.time.LocalDateTime.of(2026, 12, 7, 9, 0), StashRemind.choices(now).last().at)
        assertEquals("Late in the evening there is no \"tonight\" left", listOf("1 小时后", "明天 9:00", "后天 9:00", "下周一 9:00"), StashRemind.choices(now.withHour(21)).map { it.label })
        assertEquals("今天 20:00", StashRemind.label(now.withHour(20).withMinute(0), now))
        assertEquals("明天 9:05", StashRemind.label(now.plusDays(1).withHour(9).withMinute(5), now))
        assertEquals("周四 9:00", StashRemind.label(now.plusDays(3).withHour(9).withMinute(0), now))
        assertEquals("昨天 9:00", StashRemind.label(now.minusDays(1).withHour(9).withMinute(0), now))
        assertEquals("12月25日 9:00", StashRemind.label(java.time.LocalDateTime.of(2026, 12, 25, 9, 0), now))
        assertEquals("2027年1月2日 9:00", StashRemind.label(java.time.LocalDateTime.of(2027, 1, 2, 9, 0), now))
    }
}
