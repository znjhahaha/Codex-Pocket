package dev.codexpocket.app.ui

import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.unit.Density
import dev.codexpocket.app.data.*
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w360dp-h800dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class AssistantPermissionSettingsUiTest {
    @get:Rule val compose = createComposeRule()
    private lateinit var view: android.view.View
    private val actions = mutableListOf<AssistantAction>()
    private var connected by mutableStateOf(true)
    private val original = AssistantSettings("认真协助", "自然", "worker", "Asia/Shanghai", coordinatorModel = "chief")
    private var state by mutableStateOf(AssistantUiState(AssistantSnapshot(
        enabled = true, ready = true, fresh = true, runtimeId = "r", scopeId = "scope", settings = original), computerId = "permission-ui"))

    private fun content(theme: String = "light", font: Float = 1f) {
        compose.mainClock.autoAdvance = false
        compose.setContent { PocketTheme(theme) {
            view = LocalView.current
            val density = LocalDensity.current
            CompositionLocalProvider(LocalPocketGlass provides false, LocalDensity provides Density(density.density, font)) {
                PocketOverlayHost { AssistantScreen(state, emptyList(), listOf(AssistantRuntimeChoice("r", "电脑")),
                    emptyList(), { actions += it }, { _, _ -> }, {}, connected = connected) }
            }
        } }
        compose.settleAssistantFrames()
        compose.openAssistantPage("Settings")
    }

    private fun reveal(index: Int) {
        compose.onNodeWithTag("assistant-settings-list").performScrollToIndex(index)
        compose.settleAssistantFrames(16)
    }

    private fun save() {
        reveal(10)
        compose.onNodeWithTag("assistant-save-settings").assertIsEnabled().performClick()
        compose.settleAssistantFrames(8)
    }

    private fun capture(name: String) {
        compose.runOnIdle {
            val bitmap = android.graphics.Bitmap.createBitmap(view.width, view.height, android.graphics.Bitmap.Config.ARGB_8888)
            view.draw(android.graphics.Canvas(bitmap))
            File("build/reports/assistant-permissions/$name.png").also { it.parentFile!!.mkdirs() }.outputStream().use {
                bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it)
            }
            bitmap.recycle()
        }
    }

    @Test fun choosingFullAccessSavesOnlyPermissionAndKeepsDraftUntilConfirmed() {
        content()
        reveal(1)
        compose.onNodeWithText("按需确认").assertIsSelected()
        compose.onNodeWithText("完全访问").performClick()
        compose.settleAssistantFrames(24)
        compose.onNodeWithText("完全访问").assertIsSelected()
        assertTrue(actions.isEmpty())
        compose.onNodeWithText("允许助理执行命令、读写文件和访问网络，不再逐次请求 Codex 执行确认。").assertIsDisplayed()
        compose.onNodeWithText("保存后用于后续回复和任务。").assertIsDisplayed()
        compose.onNodeWithText("应用访问授权会在手机上询问，不必回电脑。").assertIsDisplayed()
        capture("full-access-light")
        save()
        val first = actions.single()
        assertNotNull(first.commandId)
        assertEquals(buildJsonObject { put("permission_mode", "full_access") }, first.params.obj("patch"))
        compose.runOnIdle { state = state.copy(snapshot = state.snapshot!!.copy(settings = original.copy(tone = "电脑更新的语气", model = "new-worker"))) }
        compose.settleAssistantFrames(8)
        reveal(1)
        compose.onNodeWithText("完全访问").assertIsSelected()
        save()
        assertEquals(first.commandId, actions.last().commandId)
        assertEquals(first.params, actions.last().params)
        compose.runOnIdle { state = state.copy(snapshot = state.snapshot!!.copy(settings = state.snapshot!!.settings!!.copy(permissionMode = "full_access"))) }
        compose.settleAssistantFrames(8)
        compose.onNodeWithTag("assistant-save-settings").assertIsNotEnabled()
        reveal(1)
        compose.onNodeWithText("完全访问").assertIsSelected()
        compose.onNodeWithText("按需确认").performClick()
        compose.settleAssistantFrames(24)
        compose.onNodeWithText("由 Codex 在需要时请求执行确认。").assertIsDisplayed()
        capture("ask-light")
        save()
        assertEquals(buildJsonObject { put("permission_mode", "ask") }, actions.last().params.obj("patch"))
        assertNotEquals(first.commandId, actions.last().commandId)
    }

    @Test fun fullAccessExplanationIsReadableWithLargeFont() {
        content("dark", 1.4f)
        reveal(1)
        compose.onNodeWithText("完全访问").performClick()
        compose.settleAssistantFrames(24)
        compose.onNodeWithText("完全访问").assertIsSelected()
        compose.onNodeWithText("应用访问授权会在手机上询问，不必回电脑。").assertIsDisplayed()
        capture("full-access-dark-large-font")
    }

    @Test fun savedPermissionReadbackFollowsComputerWhileOtherDraftsAndSaveGuardsRemainIntact() {
        state = state.copy(snapshot = state.snapshot!!.copy(settings = original.copy(permissionMode = "full_access")))
        content()
        reveal(1)
        compose.onNodeWithText("完全访问").assertIsSelected()
        reveal(5)
        compose.onNodeWithTag("assistant-tone").performTextReplacement("先说重点")
        compose.settleAssistantFrames(8)
        compose.runOnIdle { state = state.copy(snapshot = state.snapshot!!.copy(settings = original.copy(model = "new-worker"))) }
        compose.settleAssistantFrames(8)
        reveal(1)
        compose.onNodeWithText("按需确认").assertIsSelected()
        reveal(10)
        compose.runOnIdle { connected = false }
        compose.settleAssistantFrames(8)
        compose.onNodeWithTag("assistant-save-settings").assertIsNotEnabled()
        compose.runOnIdle { connected = true; state = state.copy(pendingActions = setOf("assistant/settings/update")) }
        compose.settleAssistantFrames(8)
        compose.onNodeWithTag("assistant-save-settings").assertIsNotEnabled()
        compose.runOnIdle { state = state.copy(pendingActions = emptySet()) }
        compose.settleAssistantFrames(8)
        compose.onNodeWithTag("assistant-save-settings").assertIsEnabled().performClick()
        assertEquals(buildJsonObject { put("tone", "先说重点") }, actions.single().params.obj("patch"))
    }
}
