package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.PocketState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertFalse
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w360dp-h720dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class ConversationSyncStatusTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private var label by mutableStateOf<String?>(null)
    private var hostClicks = 0
    private lateinit var view: android.view.View
    private fun show(compact: Boolean = false, theme: String = "light", motion: Boolean = false) {
        if (motion) compose.mainClock.autoAdvance = false
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme(theme) {
                view = LocalView.current
                CompositionLocalProvider(LocalPocketGlass provides false,
                    LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, motion),
                    LocalConversationSyncLabel provides label) {
                    Column {
                        ConversationHeader(PocketState(computerName = "我的电脑", online = true), {}, { hostClicks++ }, {}, compact)
                        Text("正在阅读的正文", Modifier.testTag("body"))
                    }
                }
            }
        } }
        compose.waitForIdle()
        if (motion) frame(64)
    }

    @Test fun refreshNeverChangesHeaderOrBodyBoundsAndReturnsToComputerName() {
        show()
        val header = compose.onNodeWithTag("conversation-header").fetchSemanticsNode().boundsInRoot
        val body = compose.onNodeWithTag("body").fetchSemanticsNode().boundsInRoot
        compose.runOnIdle { label = "更新中" }
        compose.onNodeWithText("更新中", useUnmergedTree = true).assertIsDisplayed()
        assertEquals(header, compose.onNodeWithTag("conversation-header").fetchSemanticsNode().boundsInRoot)
        assertEquals(body, compose.onNodeWithTag("body").fetchSemanticsNode().boundsInRoot)
        compose.onNodeWithTag("conversation-sync", useUnmergedTree = true)
            .assert(SemanticsMatcher.expectValue(SemanticsProperties.ProgressBarRangeInfo, ProgressBarRangeInfo.Indeterminate))
            .assert(SemanticsMatcher.keyNotDefined(SemanticsActions.OnClick))
        compose.onNode(hasClickAction() and hasAnyDescendant(hasTestTag("conversation-title")), useUnmergedTree = true).performClick()
        assertEquals(1, hostClicks)
        compose.runOnIdle { label = null }
        compose.onNodeWithText("我的电脑", useUnmergedTree = true).assertIsDisplayed()
        compose.onNodeWithTag("conversation-sync", useUnmergedTree = true).assertDoesNotExist()
        assertEquals(body, compose.onNodeWithTag("body").fetchSemanticsNode().boundsInRoot)
    }

    @Test fun compactDarkHeaderShowsOnlyAccessibleSyncIconWithoutGrowing() {
        show(compact = true, theme = "dark")
        val header = compose.onNodeWithTag("conversation-header").fetchSemanticsNode().boundsInRoot
        compose.runOnIdle { label = "更新中" }
        compose.onNodeWithTag("conversation-sync", useUnmergedTree = true)
            .assertContentDescriptionEquals("更新中").assertIsDisplayed()
        compose.onNodeWithText("更新中", useUnmergedTree = true).assertDoesNotExist()
        assertEquals(header, compose.onNodeWithTag("conversation-header").fetchSemanticsNode().boundsInRoot)
    }

    @Test fun blockedAndWaitingHeadersDoNotAdvertiseProgressInEitherLayout() {
        show()
        for (waiting in listOf("会话待恢复", "等待会话释放", "本机运行时未启动", "会话读取失败", "确认结果中", "交接失败")) {
            compose.runOnIdle { label = waiting }
            compose.onNodeWithTag("conversation-sync", useUnmergedTree = true)
                .assert(SemanticsMatcher.keyNotDefined(SemanticsProperties.ProgressBarRangeInfo))
        }
        show(compact = true)
        compose.onNodeWithTag("conversation-sync", useUnmergedTree = true)
            .assertContentDescriptionEquals("交接失败")
            .assert(SemanticsMatcher.keyNotDefined(SemanticsProperties.ProgressBarRangeInfo))
    }

    private fun frame(millis: Int, name: String? = null): IntArray {
        repeat((millis + 15) / 16) {
            compose.mainClock.advanceTimeByFrame()
            compose.waitForIdle()
        }
        return compose.runOnIdle {
            val bitmap = android.graphics.Bitmap.createBitmap(view.width, view.height, android.graphics.Bitmap.Config.ARGB_8888)
            view.draw(android.graphics.Canvas(bitmap))
            if (name != null) java.io.File("build/reports/connection-status/$name.png").also { it.parentFile!!.mkdirs() }
                .outputStream().use { bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it) }
            IntArray(bitmap.width * bitmap.height).also {
                bitmap.getPixels(it, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height)
                bitmap.recycle()
            }
        }
    }

    @Test fun aRealRecoveryAnimatesThenSettlesAndClearsWithoutMovingTheHeader() {
        label = "正在恢复会话"
        show(motion = true)
        val header = compose.onNodeWithTag("conversation-header").fetchSemanticsNode().boundsInRoot
        val first = frame(64)
        assertFalse("An active recovery must visibly move", first.contentEquals(frame(400)))
        compose.runOnIdle { label = "会话待恢复" }
        // The header crossfades the old and new labels; inspect the settled label.
        val settled = frame(320, "waiting")
        compose.onNodeWithTag("conversation-sync", useUnmergedTree = true)
            .assert(SemanticsMatcher.keyNotDefined(SemanticsProperties.ProgressBarRangeInfo))
        assertArrayEquals("A completed attempt must stop animating", settled, frame(800))
        assertEquals(header, compose.onNodeWithTag("conversation-header").fetchSemanticsNode().boundsInRoot)
        compose.runOnIdle { label = null }
        frame(320, "connected")
        compose.onNodeWithTag("conversation-sync", useUnmergedTree = true).assertDoesNotExist()
        compose.onNodeWithText("我的电脑", useUnmergedTree = true).assertIsDisplayed()
        assertEquals(header, compose.onNodeWithTag("conversation-header").fetchSemanticsNode().boundsInRoot)
    }
}
