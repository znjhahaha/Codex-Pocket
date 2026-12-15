package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.runtime.*
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk=[35],qualifiers="zh-rCN-w360dp-h800dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class AssistantQuestionNavigationTest {
    @get:Rule val compose=createAndroidComposeRule<MainActivity>()
    private val actions=mutableListOf<AssistantAction>()
    private fun frames(count:Int=30) {repeat(count) {compose.mainClock.advanceTimeByFrame();compose.waitForIdle()}}
    private fun sheet(tag:String)=compose.onNode(hasTestTag(tag) and hasAnyAncestor(hasTestTag("assistant-attention-sheet")))

    @Test fun readyEnvironmentKeepsOriginalRecoveryAccessibleAndDependentSendDisabled() {
        compose.mainClock.autoAdvance=false
        compose.activity.getSharedPreferences("assistant-drafts-v2",0).edit().clear().commit()
        val held=AssistantHeldInput("original","call","held-question","Markdown 还是纯文本？",AssistantInputTerminal.Completed,
            AssistantInputResolution.Unresolved,AssistantInputAnswer.NotSubmitted)
        val snapshot=AssistantSnapshot(enabled=true,ready=true,fresh=true,runtimeId="r",conversationId="chat",preparationStatus="ready",
            errorCode="retained_native_request_requires_response",
            startupStages=listOf("runtime","account","capabilities").map {AssistantStartupStage(it,"ready")}+
                AssistantStartupStage("coordinator","blocked","inspect_runtime_host_and_retry"),
            operations=listOf(AssistantOperation("original","Coordinator",null,AssistantOperationPhase.Completed,false,"thread",null,null,
                heldInputs=listOf(held),conversationId="chat")),recoveries=listOf(AssistantRecoveryRequest("original","n:14")))
        compose.activity.runOnUiThread {compose.activity.setContent {AssistantTestTheme {PocketOverlayHost {
            AssistantScreen(AssistantUiState(snapshot),emptyList(),emptyList(),emptyList(),actions::add,{_,_->},{})
        }}}}
        frames(60)
        assertTrue(snapshot.prepared)
        compose.onNodeWithTag("assistant-preparation-failure").assertDoesNotExist()
        compose.onNodeWithTag("assistant-prepare").assertDoesNotExist()
        compose.onNodeWithTag("assistant-workspace-draft").assertIsEnabled().performTextReplacement("恢复后继续")
        frames(2)
        // Writing stays open; what is sent waits its turn behind the request that has to be ended first.
        compose.onNodeWithTag("assistant-workspace-send").assertIsEnabled()
        compose.onNodeWithTag("assistant-send-status").assertDoesNotExist()
        compose.onNodeWithTag("assistant-attention").assertIsDisplayed().performClick();frames()
        sheet("assistant-answer:original").assertDoesNotExist()
        compose.onNodeWithTag("assistant-attention-sheet").performSemanticsAction(SemanticsActions.ScrollBy) {it(0f,300f)};frames()
        sheet("assistant-recovery-end:original:n:14").assertIsEnabled().performClick()
        val action=actions.single()
        assertEquals("assistant/respond",action.method)
        assertEquals("n:14",action.params.string("requestId"))
        assertEquals(JsonPrimitive(false),action.params.obj("response").obj("Approval")["approved"])
        assertEquals(AssistantOperationPhase.Completed,snapshot.operations.single().phase)
        assertEquals(AssistantInputResolution.Unresolved,snapshot.operations.single().heldInputs.single().resolution)
    }

    @Test fun attentionAnswersOriginalQuestionAboveLongTableAndTerminalOffersOnlyRecovery() {
        compose.mainClock.autoAdvance=false
        val reply=checkNotNull(javaClass.getResource("/assistant/luna-rc64-query.txt")).readText()
        val question=AssistantQuestion("original-question",AssistantQuestionKind.Input,"报告使用 Markdown 还是纯文本？")
        val operation=AssistantOperation("original-op","Coordinator",null,AssistantOperationPhase.Waiting,false,"thread",question,null,conversationId="chat")
        var state by mutableStateOf(AssistantUiState(AssistantSnapshot(enabled=true,ready=true,fresh=true,runtimeId="r",conversationId="chat"),
            messages=listOf(AssistantChatMessage("huge","Assistant",reply,1))))
        compose.activity.runOnUiThread {compose.activity.setContent {AssistantTestTheme {PocketOverlayHost {
            AssistantScreen(state,emptyList(),emptyList(),emptyList(),actions::add,{_,_->},{})
        }}}}
        frames(60)
        compose.onNodeWithTag("assistant-chat-list").performScrollToKey("message:huge");frames()
        compose.runOnIdle {state=state.copy(snapshot=state.snapshot!!.copy(operations=listOf(operation),activeCoordinatorOperationId=operation.id))}
        frames()
        compose.onNodeWithTag("assistant-attention").assertIsDisplayed().performClick();frames()
        sheet("assistant-answer:original-op").assertIsEnabled().performTextReplacement("Markdown");frames(2)
        // This is a single ordinary scroll in the compact sheet, not a lazy-list search through the table.
        compose.onNodeWithTag("assistant-attention-sheet").performSemanticsAction(SemanticsActions.ScrollBy) { it(0f,300f) };frames()
        sheet("assistant-respond:original-op").assertIsEnabled().performClick();frames(2)
        assertEquals(1,actions.size)
        assertEquals("assistant/respond",actions.single().method)
        assertEquals("original-question",actions.single().params.string("requestId"))
        assertEquals("Markdown",actions.single().params.obj("response").string("Answer"))

        val held=AssistantHeldInput(operation.id,"call","original-question",question.text,AssistantInputTerminal.Completed,
            AssistantInputResolution.Unresolved,AssistantInputAnswer.NotSubmitted)
        compose.runOnIdle {state=state.copy(snapshot=state.snapshot!!.copy(activeCoordinatorOperationId=null,
            operations=listOf(operation.copy(phase=AssistantOperationPhase.Completed,question=null,heldInputs=listOf(held))),
            recoveries=listOf(AssistantRecoveryRequest(operation.id,"native-pending-handle"))))}
        frames()
        sheet("assistant-answer:original-op").assertDoesNotExist()
        sheet("assistant-respond:original-op").assertDoesNotExist()
        sheet("assistant-recovery-end:original-op:native-pending-handle").assertExists()
        assertEquals("Native completion must not submit another answer or recovery by itself",1,actions.size)
    }
}
