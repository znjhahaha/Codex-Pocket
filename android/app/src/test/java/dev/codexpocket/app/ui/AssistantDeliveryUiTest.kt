package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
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
class AssistantDeliveryUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private val opened = mutableListOf<Pair<String, String>>()
    private val delivered = AssistantStageFixtures.delivered(ready = false).let { state ->
        state.copy(snapshot = state.snapshot!!.copy(jobs = state.snapshot.jobs.map { it.copy(workspaceMode = "project", branch = null, createdAtMs = 1) },
            artifacts = listOf(AssistantArtifact("report", "login", "run-login", "报告.md", "text", "## 检查结果\n\n项目检查已完成。", null, "v1", 2, "available"))),
            messages = state.messages + AssistantChatMessage("latest", "User", "下一件事", AssistantStageFixtures.At + 5_000))
    }
    private fun content(font: Float = 1f, state: () -> AssistantUiState = { delivered }) {
        compose.mainClock.autoAdvance = false
        compose.activity.runOnUiThread { compose.activity.setContent { AssistantTestTheme {
            CompositionLocalProvider(LocalDensity provides Density(LocalDensity.current.density, font)) {
                AssistantScreen(state(), emptyList(), emptyList(), emptyList(), {}, { r, t -> opened += r to t }, {})
            }
        } } }
        settle()
    }
    private fun settle() { repeat(65) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() } }
    private fun picture(name: String) = compose.runOnIdle {
        val view = compose.activity.window.decorView
        val bitmap = android.graphics.Bitmap.createBitmap(view.width, view.height, android.graphics.Bitmap.Config.ARGB_8888)
        view.draw(android.graphics.Canvas(bitmap))
        java.io.File("build/reports/assistant/$name.png").apply { parentFile?.mkdirs() }.outputStream().use {
            bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it)
        }
        bitmap.recycle()
    }

    @Test fun workOpensNativeConversationDirectlyAndFilesHaveNoRepeatedTaskFooter() {
        content()
        val card = compose.onNodeWithTag("assistant-chat-task:login").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val message = compose.onNodeWithTag("assistant-message:latest").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(card.bottom < message.top)
        val entry = compose.onNodeWithTag("assistant-work-open:login")
        assertTrue(entry.fetchSemanticsNode().boundsInRoot.height <= with(compose.density) { 76.dp.toPx() })
        picture("rc74-work-conversation")
        entry.performClick(); settle()
        assertEquals(listOf("r" to "native-login"), opened)
        compose.onNodeWithTag("assistant-task-detail-page:login").assertDoesNotExist()
        compose.onNodeWithTag("assistant-work-files:login").performClick(); settle()
        compose.onNodeWithTag("assistant-artifact-preview:report").assertIsDisplayed()
        compose.onNodeWithTag("assistant-delivery-position").assertDoesNotExist()
        compose.onNodeWithTag("assistant-delivery-next").assertDoesNotExist()
        compose.onNodeWithTag("assistant-delivery-task").assertDoesNotExist()
        compose.onNodeWithTag("assistant-artifact-save").assertDoesNotExist()
        compose.onNodeWithTag("assistant-task-draft:login").assertDoesNotExist()
        picture("rc74-file-reading")
        compose.onNodeWithTag("assistant-artifact-more").performClick(); settle()
        compose.onNodeWithTag("assistant-artifact-save").assertIsDisplayed()
        compose.onNodeWithTag("assistant-artifact-share").assertIsDisplayed()
        compose.onNodeWithTag("assistant-artifact-followup:report").performClick(); settle()
        compose.onNodeWithTag("assistant-task-draft:login").assertExists()
        compose.onNodeWithTag("assistant-back").performClick(); settle()
        compose.onNodeWithTag("assistant-message:latest").assertIsDisplayed()
    }

    @Test fun catalogFilteringAndNewVersionsKeepSelectionAtLargeText() {
        var state by mutableStateOf(delivered)
        content(font = 1.5f) { state }
        compose.onNodeWithTag("assistant-title-menu").performClick(); settle()
        compose.onNodeWithTag("assistant-menu:Artifacts").performClick(); settle()
        compose.onNodeWithTag("assistant-artifact-preview:report").assertIsDisplayed()
        compose.runOnIdle {
            val snapshot = state.snapshot!!
            state = state.copy(snapshot = snapshot.copy(artifacts = snapshot.artifacts +
                snapshot.artifacts.single().copy(id = "second", name = "说明.md", version = "v2")))
        }
        settle()
        compose.onNodeWithTag("assistant-delivery-position").assertTextEquals("1 / 2")
        compose.onNodeWithTag("assistant-delivery-pager").performTouchInput { swipeLeft() }; settle()
        compose.onNodeWithTag("assistant-artifact-preview:second").assertIsDisplayed()
        compose.onNodeWithTag("assistant-delivery-position").assertTextEquals("2 / 2")
        picture("rc74-file-pager-large-text")
        compose.onNodeWithTag("assistant-artifact-filter").performTextInput("不存在"); settle()
        compose.onNodeWithText("没有匹配的文件").assertIsDisplayed()
        compose.onNodeWithTag("assistant-artifact-filter").performTextClearance(); settle()
        compose.onNodeWithTag("assistant-artifact-preview:second").assertIsDisplayed()
        compose.onNodeWithTag("assistant-back").performClick(); settle()
        compose.onNodeWithTag("assistant-title-menu").performClick(); settle()
        compose.onNodeWithTag("assistant-menu:Artifacts").performClick(); settle()
        compose.onNodeWithTag("assistant-delivery-position").assertTextEquals("2 / 2")
    }
}
