package dev.codexpocket.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.StateRestorationTester
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File

/** Real Compose/Skia pictures and interactions; entirely synthetic operations, no model or transport. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w360dp-h800dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class AssistantActivityUiTest {
    @get:Rule val compose = createComposeRule()
    private lateinit var view: android.view.View
    private val hint = "若电脑上的 Codex 出现应用授权提示，请在电脑上处理。"
    private val failure = "电脑端应用授权等待超时，请在电脑上的 Codex 授权后再试。"
    private fun operation(status: String = "completed", phase: AssistantOperationPhase = AssistantOperationPhase.Completed) =
        AssistantOperation("op", "Coordinator", null, phase, false, "thread", null, null, conversationId = "c", activity = listOf(
            AssistantActivity("search", "web_search", "查找浏览器入口", "completed", 1_000, 3_000),
            AssistantActivity("chrome", "browser", "查看 Chrome", status, 3_000, if (status == "running") null else 35_000,
                if (status == "failed") failure else if (status == "running") hint else null)))
    private fun state(op: AssistantOperation) = AssistantUiState(AssistantStageFixtures.base.copy(conversationId = "c",
        activeCoordinatorOperationId = op.id.takeIf { op.phase == AssistantOperationPhase.Running }, operations = listOf(op)),
        listOf(AssistantChatMessage("u", "User", "看一下 Chrome", 0), AssistantChatMessage("a", "Assistant", "我看一下 Chrome。", 1_000, "op")), computerId = "pc")

    @Composable private fun Theme(theme: String = "light", font: Float = 1f, content: @Composable () -> Unit) {
        PocketTheme(theme) {
            view = LocalView.current
            val density = LocalDensity.current
            CompositionLocalProvider(LocalPocketGlass provides false, LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false),
                LocalDensity provides Density(density.density, font)) { PocketOverlayHost(content = content) }
        }
    }
    private fun capture(name: String) {
        compose.settleAssistantFrames(8)
        compose.runOnIdle {
            val bitmap = android.graphics.Bitmap.createBitmap(view.width, view.height, android.graphics.Bitmap.Config.ARGB_8888)
            view.draw(android.graphics.Canvas(bitmap))
            File("build/reports/assistant-activity/$name.png").also { it.parentFile.mkdirs() }.outputStream().use {
                bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it)
            }
            bitmap.recycle()
        }
    }

    @Test fun collapsedProcessExpandsInPlaceAndSurvivesRecreationAndSnapshotRefresh() {
        compose.mainClock.autoAdvance = false
        var op by mutableStateOf(operation())
        val restoration = StateRestorationTester(compose)
        restoration.setContent { Theme { AssistantScreen(state(op), emptyList(), emptyList(), emptyList(), {}, { _, _ -> }, {}) } }
        compose.settleAssistantFrames()
        compose.onNodeWithText("已处理").assertIsDisplayed()
        compose.onNodeWithText("· 34秒").assertIsDisplayed()
        compose.onNodeWithTag("assistant-activity-step:op:chrome").assertDoesNotExist()
        compose.onNodeWithTag("assistant-typing").assertDoesNotExist()
        capture("completed-collapsed-light")
        compose.onNodeWithTag("assistant-activity-toggle:op").performClick()
        compose.settleAssistantFrames(16)
        compose.onNodeWithTag("assistant-activity-step:op:chrome").assertIsDisplayed()
        compose.onNodeWithTag("assistant-activity-toggle:op").assert(SemanticsMatcher.expectValue(SemanticsProperties.StateDescription, "已展开"))
        capture("completed-expanded-light")
        compose.runOnIdle { op = op.copy(activity = op.activity!!.map { it.copy(detail = "已核对") }) }
        compose.settleAssistantFrames(8)
        restoration.emulateSavedInstanceStateRestore()
        compose.settleAssistantFrames()
        compose.onNodeWithTag("assistant-activity-step:op:chrome").assertIsDisplayed()
        compose.onNodeWithTag("assistant-activity-toggle:op").performClick()
        compose.settleAssistantFrames(16)
        compose.onNodeWithTag("assistant-activity-step:op:chrome").assertDoesNotExist()
    }

    @Test fun runningTimerUpdatesAndLongBrowserHintDoesNotAssertAuthorizationWait() {
        compose.mainClock.autoAdvance = false
        var clock = 35_000L
        compose.setContent { Theme { Column(Modifier.fillMaxSize().background(Pocket.colors.bg).padding(16.dp)) {
            AssistantActivityRow(operation("running", AssistantOperationPhase.Running), true, "c", { clock })
        } } }
        compose.settleAssistantFrames(8)
        compose.onNodeWithText("查看 Chrome").assertIsDisplayed()
        compose.onNodeWithText("· 34秒").assertIsDisplayed()
        compose.onNodeWithText(hint).assertIsDisplayed()
        compose.onNodeWithText("等待授权", substring = true).assertDoesNotExist()
        clock = 36_000
        compose.settleAssistantFrames(70)
        compose.onNodeWithText("· 35秒").assertIsDisplayed()
        capture("browser-running-hint-light")
    }

    @Test fun toolProgressReplacesTypingAndFinishedToolsKeepReplyWaitVisible() {
        compose.mainClock.autoAdvance = false
        var op by mutableStateOf(operation("running", AssistantOperationPhase.Running).copy(activity = null))
        compose.setContent { Theme { AssistantScreen(state(op), emptyList(), emptyList(), emptyList(), {}, { _, _ -> }, {}) } }
        compose.settleAssistantFrames()
        compose.onNodeWithTag("assistant-typing").assertIsDisplayed()
        compose.runOnIdle { op = operation("running", AssistantOperationPhase.Running) }
        compose.settleAssistantFrames(16)
        compose.onNodeWithTag("assistant-activity-toggle:op").assertIsDisplayed()
        compose.onNodeWithTag("assistant-typing").assertDoesNotExist()
        compose.runOnIdle { op = op.copy(suspended = true) }
        compose.settleAssistantFrames(8)
        compose.onNodeWithText("正在停止 · 查看 Chrome").assertIsDisplayed()
        compose.onNodeWithText("已中断").assertDoesNotExist()
        compose.runOnIdle { op = operation(phase = AssistantOperationPhase.Running) }
        compose.settleAssistantFrames(8)
        compose.onNodeWithText("已处理").assertIsDisplayed()
        compose.onNodeWithText("正在整理回复").assertIsDisplayed()
        compose.onNodeWithTag("assistant-typing").assertDoesNotExist()
        capture("processed-awaiting-reply-light")
    }

    @Test fun failedProcessIsReadableAtLargeFontAndDoesNotNavigate() {
        compose.mainClock.autoAdvance = false
        var op by mutableStateOf(operation("failed"))
        var opened = 0
        compose.setContent { Theme("dark", 1.4f) {
            AssistantScreen(state(op), emptyList(), emptyList(), emptyList(), {}, { _, _ -> opened++ }, {})
        } }
        compose.settleAssistantFrames()
        compose.onNodeWithText("有一步没成功").assertIsDisplayed()
        compose.onNodeWithTag("assistant-activity-toggle:op").performClick()
        compose.settleAssistantFrames(16)
        compose.onNodeWithText(failure).assertIsDisplayed()
        assertEquals(0, opened)
        capture("browser-failed-expanded-dark-large-font")
        compose.runOnIdle { op = op.copy(activity = op.activity!!.map { if (it.id == "chrome") it.copy(
            label = "检查非常长的浏览器标签与路径，确认窗口及页面中的当前状态后继续处理后续步骤") else it }) }
        compose.settleAssistantFrames(16)
        val text = compose.onNodeWithText("没成功 · 检查非常长的浏览器标签与路径，确认窗口及页面中的当前状态后继续处理后续步骤")
        text.assertIsDisplayed()
        val row = compose.onNodeWithTag("assistant-activity:op").fetchSemanticsNode().boundsInRoot
        val bounds = text.fetchSemanticsNode().boundsInRoot
        assertTrue(bounds.left >= row.left && bounds.right <= row.right)
        capture("long-label-expanded-dark-large-font")
    }
}
