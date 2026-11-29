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

    @Test fun handoffCarriesTheMarkerAndDropsImagePaths() {
        val note = StashNote(5, title = "首屏慢", body = "看截图 ![s](5/s.png)\n要快")
        val text = StashText.handoff(note, worktree = true)
        assertTrue(text.startsWith("[Stash #5] 首屏慢"))
        assertFalse(text.contains("5/s.png"))
        assertTrue(text.contains("worktree"))
        assertEquals(setOf(5), StashText.markers(text))
        assertTrue(StashText.reference(note).contains("> 要快"))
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
        assertTrue(stash.single().token!!.startsWith("[Stash #1] 登录失败"))
    }
}
