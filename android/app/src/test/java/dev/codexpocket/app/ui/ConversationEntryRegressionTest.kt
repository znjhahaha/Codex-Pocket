package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Column
import androidx.compose.runtime.*
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.PocketLanguage
import dev.codexpocket.app.WatchService
import dev.codexpocket.app.watchWords
import dev.codexpocket.app.R
import dev.codexpocket.wire.*
import androidx.room.Room
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import kotlinx.serialization.json.*
import org.junit.*
import org.junit.Assert.*
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w360dp-h800dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class ConversationEntryRegressionTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    @After fun reset() = PocketLanguage.choose(PocketLanguage.System)
    private fun content(block: @Composable () -> Unit) {
        compose.runOnIdle { PocketLanguage.choose(PocketLanguage.English) }
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") {
            CompositionLocalProvider(LocalPocketGlass provides false) { PocketBackdrop { block() } }
        } } }
        compose.waitForIdle()
    }
    private fun words() = compose.onAllNodes(SemanticsMatcher("all") { true }, useUnmergedTree = true)
        .fetchSemanticsNodes().flatMap { node -> node.config.getOrNull(SemanticsProperties.Text).orEmpty().map { it.text } }

    @Test fun twoDifferentNativeAnswersRemainDistinguishable() {
        val batch = QuestionBatches.blocking("rpc", Json.parseToJsonElement("""{"questions":[
            {"id":"q","question":"Which button label should we use?","options":["取消","Cancel"]}
        ]}""").jsonObject)
        val session = QuestionSession(batch)
        var sent = ""
        content { QuestionCard(batch, session, QuestionPhase.Waiting, { sent = it.single().second }) }
        val shown = words()
        compose.onNodeWithTag("question-option:q:0").performClick()
        compose.onNodeWithTag("question-submit").performClick()
        compose.waitForIdle()
        assertEquals("取消", sent)
        assertTrue(shown.toString(), shown.containsAll(listOf("取消", "Cancel")))
    }

    @Test fun projectNameAndCodeCommentAreNotAppLabels() {
        val comment = CodeComment("关闭","继续","D:/project/发送",1,1,2)
        val project = HomeProject("pc","D:/帮助")
        content { Column {
            HomeProjectChips(listOf(project), null, {}, {})
            CodeCommentGroup(listOf(comment))
        } }
        compose.onNodeWithTag("code-comment-toggle").performClick()
        compose.waitForIdle()
        compose.onNodeWithTag("home-project-" + project.id).assertContentDescriptionEquals("帮助, D:/帮助, pc")
        val shown = words()
        assertTrue(shown.toString(), shown.containsAll(listOf("帮助","关闭","继续","发送")))
    }

    @Test fun noteTitleAndTaskKeepTheOriginalWordsInEnglish() {
        val note = StashNote(1, title = "帮助", body = "- [ ] 取消")
        content {
            StashCard(note, PocketState(), emptyMap(), 0L, false, false, false,
                onClick = {}, onLongClick = {}, onDone = {})
        }
        val shown = words()
        assertTrue(shown.toString(), shown.containsAll(listOf("帮助", "取消")))
        compose.onNodeWithContentDescription("取消", useUnmergedTree = true).assertExists()
    }

    @Test fun standingNotificationFollowsLanguageWhileWatching() {
        PocketLanguage.choose(PocketLanguage.Chinese)
        val service = org.robolectric.Robolectric.buildService(WatchService::class.java).get()
        assertEquals("停止关注", service.getString(R.string.notification_watch_stop))
        PocketLanguage.choose(PocketLanguage.English)
        val (title, body, stop) = watchWords(service, PocketState(paired = true, online = false))
        assertTrue(body.startsWith("Connection lost"))
        assertEquals("Codex Pocket · background watch", title)
        assertEquals("Stop watching", stop)
    }

    @Test fun shortcutReopensTheLastSelectedConversationFromHome() = openShortcut(false)
    @Test fun shortcutDeliveredBeforeTheScreenMountsIsNotLost() = openShortcut(true)

    @Suppress("UNCHECKED_CAST")
    private fun openShortcut(beforeMount: Boolean) {
        val app = compose.activity.application
        val chat = ChatEntity(ThreadKey("pc","store","chat"), "runtime","cli","Alpha","","D:/demo",1,"idle",false)
        val db = Room.inMemoryDatabaseBuilder(app, PocketDatabase::class.java).build()
        val storage = object : PairingStorage {
            override fun load(): PairedComputer? = null
            override fun save(pair: PairedComputer) = Unit
            override fun forget() = Unit
        }
        val repo = PocketRepository(app, { error("No connection") }, storage, db, emptyFlow())
        fun field(name: String) = PocketRepository::class.java.getDeclaredField(name).apply { isAccessible = true }
        val state = field("_state").get(repo) as MutableStateFlow<PocketState>
        try {
            compose.waitUntil(5000) { repo.state.value.initialized }
            runBlocking { db.dao().putChat(chat) }
            field("pair").set(repo, PairedComputer(ConnectionConfig("wss://fixture.invalid","room","fixture-token","00".repeat(32)), "phone","fixture-secret","pc","Fixture"))
            state.update { it.copy(paired = true, online = false, selected = chat, chats = listOf(chat), computerId = "pc", glassEffects = false) }
            if (beforeMount) runBlocking { repo.openChat(chat.key).join() }
            compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") {
                val current by repo.state.collectAsState()
                PocketRoot(current, repo)
            } } }
            compose.waitForIdle()
            if (!beforeMount) {
                compose.onNodeWithTag("home-chat-" + chat.key.encoded).assertExists()
                runBlocking { repo.openChat(chat.key).join() }
            }
            compose.waitForIdle()
            compose.onNodeWithTag("conversation-title", useUnmergedTree = true).assertTextEquals(chat.title)
        } finally {
            compose.activity.runOnUiThread { compose.activity.setContent {} }
            compose.waitForIdle()
            runBlocking { (field("scope").get(repo) as CoroutineScope).coroutineContext[Job]!!.cancelAndJoin() }
            db.close()
        }
    }
}
