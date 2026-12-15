package dev.codexpocket.app.ui

import android.graphics.Bitmap
import android.graphics.Canvas
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.ui.kit.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w360dp-h1000dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class MarkdownMathUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private val source = """最后一个状态：

\[
\begin{aligned}
F(4,5)&=\max\{F(3,5),F(3,3)+16\}\\
&=\max\{33,22+16\}\\
&=38.
\end{aligned}
\]

- 选取 \(F(4,5)>F(3,5)\)
- 分数 ${'$'}\frac{1}{2}${'$'}、根号 ${'$'}\sqrt{x}${'$'}与正文同行。

| 变量 | 结果 |
|---|---|
| \(x_i\) | ${'$'}\sum_{i=1}^n i${'$'} |

因此最终答案为：

\[\boxed{x^*=(1,1,0,1),\quad W=5,\quad V=38}\]
"""
    private fun show(theme: String) {
        compose.mainClock.autoAdvance = false
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme(theme) { ProvideMarkdownRendering {
                PSurface(color = Pocket.colors.bg) {
                    Column(Modifier.fillMaxSize().padding(20.dp).verticalScroll(rememberScrollState())) { MarkdownText(source, "math-visual") }
                }
            } }
        } }
        compose.waitUntil(25_000) {
            compose.mainClock.advanceTimeByFrame()
            compose.onAllNodesWithTag("math-block").fetchSemanticsNodes().size == 2
        }
        compose.waitForIdle()
    }
    private fun capture(name: String) = compose.runOnIdle {
        val view = compose.activity.window.decorView
        val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        view.draw(Canvas(bitmap))
        java.io.File("build/reports/math/$name.png").also { it.parentFile.mkdirs() }.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        bitmap.recycle()
    }
    @Test fun alignedBoxedAndTableStayInsideNarrowLightScreen() {
        show("light")
        val root = compose.onRoot().fetchSemanticsNode().boundsInRoot
        compose.onAllNodesWithTag("math-block").fetchSemanticsNodes().forEach {
            assertTrue(it.boundsInRoot.width <= root.width)
            assertTrue(it.boundsInRoot.height > 20)
        }
        compose.onNodeWithTag("markdown-table").assertExists()
        capture("light-360")
    }
    @Test fun formulaeRemainVisibleInDarkTheme() { show("dark"); capture("dark-360") }

    @Test @Config(qualifiers = "zh-rCN-w320dp-h1000dp-xxhdpi")
    fun largeTextAllowsWideFormulaToScrollAndKeepsTableCopy() {
        org.robolectric.RuntimeEnvironment.setFontScale(1.4f)
        show("light")
        compose.onAllNodesWithTag("math-block").onFirst().performTouchInput { swipeLeft() }
        compose.onNodeWithText("复制表格").performClick()
        compose.runOnIdle {
            val clipboard = compose.activity.getSystemService(android.content.ClipboardManager::class.java)
            val copied = clipboard.primaryClip!!.getItemAt(0).text.toString()
            assertTrue(copied.contains("\\sum_{i=1}^n i"))
        }
        capture("light-320-large-text")
    }
}
