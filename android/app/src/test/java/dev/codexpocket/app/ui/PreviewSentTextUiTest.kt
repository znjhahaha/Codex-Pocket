package dev.codexpocket.app.ui

import android.graphics.Bitmap
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.unit.dp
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

/** A hand-over from a preview in its bubble: a link to the page and the reader's words, with the rest behind the link. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class PreviewSentTextUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private val opened = mutableListOf<Pair<Int, String>>()
    private val pins = listOf(PreviewPin(1, "body > button.checkout", "button", "去结算", 16, 311, 120, 31,
        styles = "font-size 13px; font-weight 400; color rgb(255, 255, 255)", note = "Make this button full width with min-height 48px."))

    private fun bubble(text: String, canOpen: Boolean = true) {
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") { PocketBackdrop {
            CompositionLocalProvider(LocalPreviewOpen provides (if (canOpen) ({ port: Int, path: String -> opened += port to path; Unit }) else null)) {
                Box(Modifier.fillMaxSize().background(Pocket.colors.bg).padding(top = 120.dp, end = 16.dp), contentAlignment = Alignment.TopEnd) {
                    PSurface(shape = RoundedCornerShape(22.dp), color = Pocket.colors.fillStrong, modifier = Modifier.widthIn(max = 330.dp)) {
                        Column(Modifier.padding(horizontal = 16.dp, vertical = 11.dp)) {
                            SelectionContainer { SentReferenceText(text, buildJsonObject {}, Modifier.testTag("sent")) }
                        }
                    }
                }
            }
        } } } }
        compose.waitForIdle()
    }
    private fun exists(tag: String) = compose.onAllNodesWithTag(tag, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
    private fun shown() = compose.onAllNodes(isRoot()).fetchSemanticsNodes().joinToString("\n") { root ->
        fun words(node: androidx.compose.ui.semantics.SemanticsNode): String = (node.config.getOrNull(androidx.compose.ui.semantics.SemanticsProperties.Text)
            ?.joinToString(" ") { it.text }.orEmpty() + " " + node.children.joinToString(" ", transform = ::words))
        words(root)
    }
    private fun capture(name: String) = compose.runOnIdle {
        val view = compose.activity.window.decorView
        val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        view.draw(android.graphics.Canvas(bitmap))
        java.io.File("build/reports/preview/$name.png").also { it.parentFile.mkdirs() }.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        bitmap.recycle()
    }

    @Test fun pinsAreALinkAndTheReadersWordsAndTheLinkOpensWhatCodexWasGiven() {
        bubble(PreviewReport.annotations(5190, "/cart?order=42#pay", 411, 668, desktop = false, pins = pins, shots = listOf(listOf(1))))
        assertTrue(exists("preview-sent-link"))
        compose.onNodeWithTag("preview-sent-link", useUnmergedTree = true).assertTextContains("localhost:5190/", substring = true)
        compose.onNodeWithTag("preview-sent-link", useUnmergedTree = true).assertTextContains("标了 1 处", substring = true)
        compose.onNodeWithText("① Make this button full width with min-height 48px.").assertIsDisplayed()
        val words = shown()
        for (hidden in listOf("我在预览", "红框", "元素：", "位置：", "样式：", "font-size")) assertFalse("$hidden is shown in the bubble: $words", hidden in words)
        capture("sent-pins")
        compose.onNodeWithContentDescription("预览的页面", useUnmergedTree = true).performClick()
        compose.waitForIdle()
        compose.onNodeWithTag("preview-sent-menu").assertExists()
        compose.onNodeWithText("手机视口 411×668 · 标了 1 处").assertExists()
        compose.onNodeWithText("元素：`body > button.checkout`，文字“去结算”").assertExists()
        compose.onNodeWithText("位置：x 16, y 311，宽 120，高 31").assertExists()
        capture("sent-pins-open")
        compose.onNodeWithTag("preview-sent-open").performClick()
        compose.waitForIdle()
        assertEquals(listOf(5190 to "/cart?order=42#pay"), opened)
        assertFalse(exists("preview-sent-menu"))
    }

    @Test fun wordsAroundTheHandOverStayAndWhatThePageReportedIsOnlyTheLink() {
        val logs = listOf(PreviewLog(PreviewLog.Kind.Error, "Uncaught ReferenceError: x is not defined", "/:20"), PreviewLog(PreviewLog.Kind.Request, "GET /api/cart → 500"))
        bubble("先修这个：\n\n" + PreviewReport.problems(5173, "/cart", logs) + "\n\n改完告诉我", canOpen = false)
        compose.onNodeWithText("先修这个：").assertIsDisplayed()
        compose.onNodeWithText("改完告诉我").assertIsDisplayed()
        compose.onNodeWithTag("preview-sent-link", useUnmergedTree = true).assertTextContains("页面报告的 2 个问题", substring = true)
        assertFalse(shown().contains("ReferenceError"))
        compose.onNodeWithContentDescription("预览的页面", useUnmergedTree = true).performClick()
        compose.waitForIdle()
        compose.onNodeWithText("报错 Uncaught ReferenceError: x is not defined（/:20）").assertExists()
        assertFalse(exists("preview-sent-open"))
    }

    @Test fun aMessageThatIsNotAHandOverIsShownAsItWas() {
        bubble("打开 localhost:5190/ 看看首页")
        assertFalse(exists("preview-sent-link"))
        compose.onNodeWithText("打开 localhost:5190/ 看看首页").assertIsDisplayed()
    }
}
