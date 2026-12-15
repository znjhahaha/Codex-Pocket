package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.runtime.*
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.text.AnnotatedString
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w360dp-h800dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class AssistantStartupUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private val actions = mutableListOf<AssistantAction>()
    private val environment = listOf("runtime", "account", "capabilities").map { AssistantStartupStage(it, "ready") }
    private val starting = AssistantSnapshot(enabled = true, ready = false, scopeId = "scope", runtimeId = "runtime",
        conversationId = "main:a", preparationStatus = "starting")
    private fun content(state: () -> AssistantUiState) {
        compose.mainClock.autoAdvance = false
        compose.activity.getSharedPreferences("assistant-drafts-v2", 0).edit().clear().commit()
        compose.activity.runOnUiThread { compose.activity.setContent { AssistantTestTheme {
            AssistantScreen(state(), emptyList(), emptyList(), emptyList(), actions::add, { _, _ -> }, {})
        } } }
        settle()
    }
    private fun settle() { repeat(60) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() } }
    private fun typeDraft(text: String) {
        compose.onNodeWithTag(AssistantDraft).performTextInput(text)
        // The clock is frozen for PDots. Deliver the text edit to the composer's
        // next frame before observing the derived send-button semantics.
        repeat(2) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }
        compose.onNodeWithTag(AssistantDraft).assertTextEquals(text)
    }

    @Test fun newConversationKeepsTextEnteredBeforeItsFirstReadCompletes() {
        val ready = starting.copy(ready = true, preparationStatus = "ready", protocolVersion = 2, acceptingMessages = true)
        var state by mutableStateOf(AssistantUiState(ready, computerId = "conversation-read-ui"))
        content { state }
        typeDraft("原会话草稿")
        compose.runOnIdle {
            state = state.copy(snapshot = ready.copy(conversationId = "chat-new"), selectedConversationId = "chat-new",
                loading = true, pendingActions = setOf("assistant/v2/conversation/create"))
        }
        settle()
        assertTrue(state.snapshot!!.prepared)
        compose.onNodeWithTag(AssistantDraft)
            .assert(SemanticsMatcher.expectValue(SemanticsProperties.EditableText, AnnotatedString("")))
            .assertIsEnabled()
        typeDraft("新会话读取期间写下的内容")
        compose.onNodeWithTag(AssistantSend).assertIsNotEnabled()
        val binding = state.snapshot!!.composerBinding(state.computerId)
        val preferences = compose.activity.getSharedPreferences("assistant-drafts-v2", 0)
        assertEquals("新会话读取期间写下的内容", preferences.getString("main:${binding.scopeKey}", null))
        compose.runOnIdle { state = state.copy(loading = false, pendingActions = emptySet(), snapshot = state.snapshot!!.copy(fresh = true)) }
        settle()
        compose.onNodeWithTag(AssistantDraft).assertTextEquals("新会话读取期间写下的内容")
        compose.onNodeWithTag(AssistantSend).assertIsEnabled()
        compose.runOnIdle { state = state.copy(snapshot = ready, selectedConversationId = ready.conversationId) }
        settle()
        compose.onNodeWithTag(AssistantDraft).assertTextEquals("原会话草稿")
        compose.runOnIdle { state = state.copy(snapshot = ready.copy(conversationId = "chat-new"), selectedConversationId = "chat-new") }
        settle()
        compose.onNodeWithTag(AssistantDraft).assertTextEquals("新会话读取期间写下的内容")
        compose.onNodeWithTag(AssistantSend).assertIsEnabled().performClick()
        assertEquals(binding, actions.single().composerBinding)
        assertEquals("新会话读取期间写下的内容", actions.single().params.string("message"))
    }

    @Test fun startingAndOldReconciliationKeepComposerOpenWithDotsBesideTheMessage() {
        var state by mutableStateOf(AssistantUiState(starting, computerId = "startup-ui", pendingActions = setOf("assistant/prepare")))
        content { state }
        compose.onNodeWithTag("assistant-prepare-card").assertDoesNotExist()
        compose.onNodeWithTag("assistant-prepare").assertDoesNotExist()
        typeDraft("开始整理")
        compose.onNodeWithTag(AssistantSend).assertIsEnabled().performClick()
        settle()
        val sent = actions.single()
        compose.onNodeWithTag("assistant-send-waiting:${sent.commandId}").assertIsDisplayed()
        compose.onNodeWithTag("assistant-send-failure:${sent.commandId}").assertDoesNotExist()
        compose.runOnIdle { state = state.copy(snapshot = starting.copy(preparationStatus = "recoverable_error",
            errorCode = "assistant_runtime_unavailable", startupStages = environment + AssistantStartupStage("coordinator", "reconciling")), pendingActions = emptySet()) }
        settle()
        compose.onNodeWithTag("assistant-preparation-failure").assertDoesNotExist()
        compose.onNodeWithTag("assistant-prepare").assertDoesNotExist()
        // The steps of getting ready are never named. If the wait does not end, what stands here is the plain sentence
        // about where a message written now will go (see AssistantPresenceTest), so only the old wording is ruled out.
        compose.onNodeWithText("正在核对运行状态").assertDoesNotExist()
        compose.onNodeWithText("马上就好").assertDoesNotExist()
        compose.onNodeWithTag("assistant-send-failure:${sent.commandId}").assertDoesNotExist()
        typeDraft("另一个独立目标")
        compose.onNodeWithTag(AssistantSend).assertIsEnabled().performClick()
        assertEquals(2, actions.size)
        assertNotEquals(sent.commandId, actions.last().commandId)
    }

    @Test fun unknownRemainsWaitingAndOnlyDefiniteFailureShowsTheRedRetryAction() {
        val state = AssistantUiState(starting.copy(ready = true, preparationStatus = "ready"), computerId = "receipt-ui")
        content { state }
        typeDraft("发送一次")
        compose.onNodeWithTag(AssistantSend).assertIsEnabled().performClick()
        val sent = actions.single()
        val store = AssistantOutbox(compose.activity.getSharedPreferences("assistant-drafts-v2", 0))
        val key = sent.composerBinding!!.receiptKey(sent.commandId!!)
        compose.runOnIdle { store.settle(key, "unknown") }
        settle()
        compose.onNodeWithTag("assistant-send-waiting:${sent.commandId}").assertContentDescriptionEquals("正在核对发送结果")
        compose.onNodeWithTag("assistant-send-failure:${sent.commandId}").assertDoesNotExist()
        assertNull(store.retry(key))
        compose.runOnIdle { store.settle(key, "rejected", "所选模型不可用，请更换模型后重试") }
        settle()
        compose.onNodeWithTag("assistant-send-waiting:${sent.commandId}").assertDoesNotExist()
        compose.onNodeWithTag("assistant-send-failure:${sent.commandId}").assertIsDisplayed().performClick()
        settle()
        compose.onNodeWithText("所选模型不可用，请更换模型后重试").assertExists()
        compose.onNodeWithTag("assistant-send-retry:${sent.commandId}").assertIsEnabled().performClick()
        assertEquals(2, actions.size)
        assertEquals(sent.params, actions.last().params)
        assertEquals(sent.composerBinding, actions.last().composerBinding)
        assertEquals(sent.commandId, store.all().single().messageId)
    }
}
