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
class AssistantStorageUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private val actions = mutableListOf<AssistantAction>()
    private val ready = AssistantSnapshot(enabled=true,ready=true,runtimeId="r",scopeId="scope",conversationId="chat-old",fresh=true,
        defaultFolder="D:/Pocket/default")
    private fun frames(count:Int = 30) { repeat(count) { compose.mainClock.advanceTimeByFrame(); compose.waitForIdle() } }
    private fun content(snapshot:AssistantSnapshot = ready, currentState:(()->AssistantUiState)? = null) {
        compose.mainClock.autoAdvance=false
        compose.activity.getSharedPreferences("assistant-drafts-v2",0).edit().clear().commit()
        val state=AssistantUiState(snapshot,computerId="storage-ui",conversations=listOf(
            AssistantConversation("existing","已有会话",1,1,folder="E:/Pocket/materials",storagePath="E:/Pocket/materials/pocket-chat-existing")))
        compose.activity.runOnUiThread {compose.activity.setContent {AssistantTestTheme {PocketOverlayHost {
            AssistantScreen(currentState?.invoke() ?: state,emptyList(),listOf(AssistantRuntimeChoice("r","当前电脑")),emptyList(),actions::add,{_,_->},{})
        }}}}
        frames(60)
    }
    private fun openSettings() {
        compose.onNodeWithTag("assistant-title-menu").performClick();frames()
        compose.onNodeWithTag("assistant-menu:Settings").performClick();frames()
    }
    private fun openFolderPicker() {
        compose.onNodeWithTag("assistant-title-menu").performClick();frames()
        compose.onNodeWithTag("assistant-menu:History").performClick();frames()
        compose.onNodeWithTag("assistant-history-new-folder").performClick();frames()
    }
    private fun created()=actions.filter {it.method=="assistant/v2/conversation/create"}
    private fun enterFolder(path:String) {
        compose.onNodeWithTag("assistant-folder-custom").performClick();frames(2)
        compose.onNodeWithTag("assistant-folder-path").performTextReplacement(path);frames(2)
    }

    @Test fun newConversationWaitsForDirectoryChoiceAndSendsOnlyTheSelectedMaterialParent() {
        content()
        openFolderPicker()
        assertTrue("Opening the picker must not create a conversation",created().isEmpty())
        enterFolder("relative/path")
        compose.onNodeWithTag("assistant-folder-confirm").assertIsNotEnabled()
        compose.onNodeWithTag("assistant-folder-choice:E:/Pocket/materials").performScrollTo().performClick();frames(2)
        compose.onNodeWithTag("assistant-folder-confirm").performScrollTo().assertIsEnabled().performClick()
        assertEquals("E:/Pocket/materials",created().single().params.string("folder"))
        assertEquals(setOf("folder"),created().single().params.keys)
    }

    @Test fun defaultChoiceOmitsFolderAndLeavesExistingDraftInItsConversation() {
        content()
        compose.onNodeWithTag("assistant-workspace-draft").performTextReplacement("保留原草稿");frames(2)
        // A new conversation asks nothing: it starts at once where the settings keep material.
        compose.onNodeWithTag("assistant-new-conversation").performClick();frames()
        compose.onNodeWithTag("assistant-folder-sheet").assertDoesNotExist()
        assertEquals("assistant/v2/conversation/create",actions.single().method)
        assertTrue(actions.single().params.isEmpty())
        compose.onNodeWithTag("assistant-workspace-draft").assertTextEquals("保留原草稿")
    }

    @Test fun firstConfigurationCarriesFolderOnlyWhenEnabled() {
        content(ready.copy(enabled=false,ready=false))
        openSettings()
        compose.onNodeWithTag("assistant-default-folder").performClick();frames()
        enterFolder("D:/Pocket/first")
        compose.onNodeWithTag("assistant-folder-confirm").performScrollTo().performClick();frames()
        assertTrue("A folder choice before enabling is only a draft",actions.isEmpty())
        compose.onNodeWithTag("assistant-enable").performScrollTo().performClick()
        assertEquals("assistant/enable",actions.single().method)
        assertEquals("D:/Pocket/first",actions.single().params.string("folder"))
    }

    @Test fun readyAssistantCanSaveADefaultWithoutChangingItsTaskProject() {
        content();openSettings()
        compose.onNodeWithTag("assistant-default-folder").performClick();frames()
        enterFolder("D:/Pocket/next")
        compose.onNodeWithTag("assistant-folder-confirm").performScrollTo().performClick()
        assertEquals("assistant/prepare",actions.single().method)
        assertEquals(setOf("folder"),actions.single().params.keys)
        assertEquals("D:/Pocket/next",actions.single().params.string("folder"))
    }

    @Test fun saveKeepsThePathAndErrorUntilFreshReadbackConfirmsIt() {
        var state by mutableStateOf(AssistantUiState(ready,computerId="storage-ui"))
        content(currentState={state});openSettings()
        compose.onNodeWithTag("assistant-default-folder").performClick();frames()
        enterFolder("D:/Pocket/next")
        compose.onNodeWithTag("assistant-folder-confirm").performScrollTo().performClick();frames()
        compose.runOnIdle {state=state.copy(unconfirmedActions=setOf("assistant/prepare"))};frames()
        compose.onNodeWithTag("assistant-folder-confirm").assertIsNotEnabled()
        compose.onNodeWithTag("assistant-folder-path")
            .assert(SemanticsMatcher.expectValue(SemanticsProperties.EditableText, AnnotatedString("D:/Pocket/next")))
        assertEquals(1,actions.size)
        compose.runOnIdle {state=state.copy(unconfirmedActions=emptySet(),error="目录不可写")};frames()
        compose.onNodeWithTag("assistant-folder-feedback").assertTextEquals("目录不可写")
        compose.onNodeWithTag("assistant-folder-path")
            .assert(SemanticsMatcher.expectValue(SemanticsProperties.EditableText, AnnotatedString("D:/Pocket/next")))
        compose.runOnIdle {state=state.copy(error=null,snapshot=ready.copy(defaultFolder="D:/Pocket/next",fresh=false))};frames()
        compose.onNodeWithTag("assistant-folder-sheet").assertExists()
        compose.runOnIdle {state=state.copy(snapshot=state.snapshot!!.copy(fresh=true))};frames()
        compose.onNodeWithTag("assistant-folder-sheet").assertDoesNotExist()
        compose.onNodeWithTag("assistant-default-folder").assertTextContains("D:/Pocket/next")
        assertEquals("Readback must not resubmit the operation",1,actions.size)
    }

    @Test fun legacyReadStillOffersDefaultAndOfflinePickerCannotSubmit() {
        var state by mutableStateOf(AssistantUiState(ready.copy(defaultFolder=null),computerId="storage-ui"))
        var connected by mutableStateOf(true)
        compose.mainClock.autoAdvance=false
        compose.activity.runOnUiThread {compose.activity.setContent {AssistantTestTheme {PocketOverlayHost {
            AssistantScreen(state,emptyList(),emptyList(),emptyList(),actions::add,{_,_->},{},connected=connected)
        }}}}
        frames(60)
        openFolderPicker()
        compose.onNodeWithTag("assistant-folder-default").assertIsSelected()
        compose.runOnIdle {connected=false};frames()
        compose.onNodeWithTag("assistant-folder-confirm").assertIsNotEnabled()
        assertTrue(created().isEmpty())
        // Out of reach, the button for a new conversation starts nothing either.
        compose.runOnIdle {connected=true};frames()
    }
}
