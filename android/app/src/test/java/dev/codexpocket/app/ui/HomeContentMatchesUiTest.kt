package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.runtime.*
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.text.font.FontWeight
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.PocketLanguage
import dev.codexpocket.app.PocketStrings
import dev.codexpocket.app.data.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The conversations in which something said matches the home search, listed under those whose title does. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
class HomeContentMatchesUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private val computer = "home-test-pc"
    private fun chat(id: String, title: String) = PocketPreviewStates.chats.first().copy(key = ThreadKey(computer, "home-test-store", id), title = title,
        pinned = false, archived = false, status = "completed")
    private fun hit(snippet: String, word: String, item: String) = snippet.indexOf(word).let { ContentHit("assistant", snippet, it, it + word.length, "t1", item) }
    private fun match(id: String, title: String, vararg hits: ContentHit, count: Int = hits.size, pc: String = computer) =
        ContentMatch(ThreadKey(pc, "home-test-store", id), "history:home-test-store", "desktop", title, "D:/work/shop", 0, false, hits.toList(), count)
    private val several = match("several", "Cart totals", hit("there is a needle in the hay", "needle", "i1"), hit("needle again", "needle", "i2"), count = 4)
    private val single = match("single", "", hit("只有一根 needle 在这里", "needle", "i1"))
    private val elsewhere = match("elsewhere", "Another computer's", hit("needle", "needle", "i1"), pc = "other-pc")

    private var found by mutableStateOf(ContentSearchState())
    private val searches = mutableListOf<Pair<String, Boolean>>()
    private var mores = 0
    private val opened = mutableListOf<Pair<ContentMatch, ContentHit>>()

    private fun content(vararg chats: ChatEntity, searchable: Boolean = true) {
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") { PocketBackdrop {
            ChatsHome(PocketPreviewStates.home.copy(chats = chats.toList(), computerId = computer), {}, {}, { _, _, _ -> }, {}, {},
                content = if (searchable) HomeContentSearch(found, { query, archived -> searches += query to archived }, { mores++ }, { match, hit -> opened += match to hit }) else null)
        } } } }
        compose.waitForIdle()
    }
    private fun type(text: String) {
        if (compose.onAllNodesWithContentDescription("搜索对话").fetchSemanticsNodes().isEmpty()) compose.onNodeWithContentDescription("搜索会话").performClick()
        compose.onNodeWithContentDescription("搜索对话").performTextReplacement(text)
    }
    private fun exists(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun row(match: ContentMatch) = "home-content-${match.key.encoded}"
    private fun top(tag: String) = compose.onNodeWithTag(tag).fetchSemanticsNode().boundsInRoot.top

    @Test fun whatWasSaidIsListedUnderTheTitlesWithTheWordsFoundInThePagesInk() {
        val titled = chat("titled", "Find the needle")
        content(titled, chat("other", "Fix the login page"))
        assertFalse(exists("home-group-content"))
        type("needle")
        compose.runOnIdle { assertEquals("needle" to false, searches.last()) }
        assertFalse("nothing is listed for words the computer has not answered for yet", exists("home-group-content"))
        compose.runOnIdle { found = ContentSearchState(query = "needle", matches = listOf(several, single, elsewhere)) }
        compose.onNodeWithText("内容匹配").assertIsDisplayed()
        compose.onNodeWithTag("home-group-content").assert(SemanticsMatcher.expectValue(SemanticsProperties.StateDescription, "2 个会话"))
        assertFalse(exists("home-content-loading"))
        assertTrue("under the conversations whose title says it", top("home-chat-${titled.key.encoded}") < top("home-group-content"))
        assertTrue(top("home-group-content") < top(row(several)) && top(row(several)) < top(row(single)))
        assertFalse("a conversation of another computer is not this list's", exists(row(elsewhere)))
        compose.onNodeWithTag(row(several)).assertIsDisplayed().assert(hasText("Cart totals"))
        // The project, then the line around the first match; the match itself stands out in it.
        val line = compose.onNodeWithTag("home-content-snippet-${several.key.encoded}", useUnmergedTree = true).assertIsDisplayed()
            .fetchSemanticsNode().config[SemanticsProperties.Text].single()
        assertEquals("shop · there is a needle in the hay", line.text)
        val bold = line.spanStyles.single { it.item.fontWeight == FontWeight.SemiBold }
        assertEquals("needle", line.text.substring(bold.start, bold.end))
        // A conversation without a title is the app's "untitled", and its line is the person's own words.
        compose.onNodeWithTag(row(single)).assert(hasText(compose.activity.getString(dev.codexpocket.app.R.string.untitled_chat)))
            .assert(hasText("shop · 只有一根 needle 在这里"))
    }

    @Test fun furtherMessagesAreCountedOnTheRowAndTappingItOpensTheConversationAtTheFirst() {
        content()
        type("needle")
        compose.runOnIdle { found = ContentSearchState(query = "needle", matches = listOf(several, single)) }
        val count = "home-content-count-${several.key.encoded}"
        compose.onNodeWithTag(count, useUnmergedTree = true).assertIsDisplayed().assertTextEquals("+3").assert(hasContentDescription("另有 3 条消息匹配"))
        assertFalse("one message is the row itself", compose.onAllNodesWithTag("home-content-count-${single.key.encoded}", useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty())
        compose.onNodeWithTag(row(several)).performClick()
        compose.onNodeWithTag(row(single)).performClick()
        compose.runOnIdle { assertEquals(listOf(several to several.hits[0], single to single.hits[0]), opened) }
    }

    @Test fun theFootGoesOnWithASearchTheComputerLeftUnfinishedOrHasMoreOf() {
        content()
        type("needle")
        compose.runOnIdle { found = ContentSearchState(query = "needle", matches = listOf(several), truncated = true, more = true) }
        compose.onNodeWithTag("home-content-continue").assertIsDisplayed().assertIsEnabled()
        compose.onNodeWithText("搜索不完整，继续搜索").assertIsDisplayed()
        compose.onNodeWithTag("home-content-continue").performClick()
        compose.runOnIdle { assertEquals(1, mores) }
        // While the computer is reading on, the foot waits and the header's mark turns.
        compose.runOnIdle { found = found.copy(loading = true) }
        compose.onNodeWithTag("home-content-continue").assertIsNotEnabled()
        assertTrue(exists("home-content-loading"))
        compose.onNodeWithTag("home-group-content").assert(SemanticsMatcher.expectValue(SemanticsProperties.StateDescription, "正在搜索对话内容"))
        compose.runOnIdle { found = found.copy(loading = false, truncated = false) }
        compose.onNodeWithText("显示更多").assertIsDisplayed()
        compose.runOnIdle { found = found.copy(more = false) }
        compose.waitForIdle()
        assertFalse(exists("home-content-continue"))
    }

    @Test fun nothingIsListedForOtherWordsThanTheOnesInTheField() {
        content()
        type("needle")
        compose.runOnIdle { found = ContentSearchState(query = "needle", matches = listOf(several)) }
        compose.onNodeWithTag(row(several)).assertIsDisplayed()
        // The answer on screen is for words since typed over.
        type("needles")
        compose.waitForIdle()
        assertFalse(exists("home-group-content"))
        compose.runOnIdle { assertEquals("needles" to false, searches.last()) }
        // A first answer still on its way shows the group with its mark turning and no rows.
        compose.runOnIdle { found = ContentSearchState(query = "needles", loading = true) }
        compose.onNodeWithTag("home-group-content").assertIsDisplayed()
        assertTrue(exists("home-content-loading"))
        assertFalse(exists(row(several)))
    }

    @Test fun inEnglishTheCountsOfTheGroupAndOfARowTakeTheirForm() {
        fun en(text: String) = PocketStrings.translate(text, PocketLanguage.English)
        assertEquals("1 conversation", en("1 个会话"))
        assertEquals("2 conversations", en("2 个会话"))
        assertEquals("1 more message matches", en("另有 1 条消息匹配"))
        assertEquals("3 more messages match", en("另有 3 条消息匹配"))
        assertEquals("Found in messages", en("内容匹配"))
        assertEquals("Search incomplete. Continue", en("搜索不完整，继续搜索"))
    }

    @Test fun aComputerThatCannotSearchWhatWasSaidIsAskedNothingAndShowsNoGroup() {
        found = ContentSearchState(query = "needle", matches = listOf(several))
        content(searchable = false)
        type("needle")
        compose.waitForIdle()
        assertFalse(exists("home-group-content"))
        assertTrue(searches.isEmpty())
    }
}
