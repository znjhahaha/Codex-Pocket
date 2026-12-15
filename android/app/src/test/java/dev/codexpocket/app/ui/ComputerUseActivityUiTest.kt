package dev.codexpocket.app.ui

import android.graphics.Bitmap
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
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
import kotlin.math.roundToInt

/** Steps Codex takes on the computer's screen read the way Codex shows them: the step's own title and the screen or the pointer. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class ComputerUseActivityUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private var serial = 0
    private lateinit var view: android.view.View
    private var density = 1f

    private fun step(title: String?, code: String, status: String = "completed", output: String = "ok", server: String = "cua_repl",
        asText: Boolean = false, browser: Boolean = false): TimelineItem = TimelineItem.from("turn", buildJsonObject {
        put("id", "cua-${serial++}"); put("type", "mcpToolCall"); put("status", status); put("tool", "js"); put("server", server)
        put("pluginId", if (server == "cua_repl") "unified-computer-use@openai-bundled" else "other@somewhere")
        val arguments = buildJsonObject { put("code", code); title?.let { put("title", it) } }
        if (asText) put("arguments", arguments.toString()) else put("arguments", arguments)
        put("result", buildJsonObject {
            put("content", buildJsonArray { add(buildJsonObject { put("type", "text"); put("text", output) }) })
            if (browser) put("_meta", buildJsonObject {
                put("codex/browserUse", true); put("codex/toolSurface", buildJsonObject { put("kind", "browserUse"); put("browserFamily", "edge") })
            })
        })
    }, complete = status in setOf("completed", "failed"))

    private fun content(block: @Composable () -> Unit) {
        compose.mainClock.autoAdvance = false
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") {
            view = LocalView.current; density = LocalDensity.current.density
            CompositionLocalProvider(LocalPocketGlass provides false,
                LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) {
                PSurface(Modifier.fillMaxSize()) { ProvideMarkdownRendering { Column { block() } } }
            }
        } } }
        compose.waitForIdle()
    }
    private fun advance() { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }
    private fun await(text: String) = compose.waitUntil(10_000) {
        advance(); compose.onAllNodes(hasText(text, substring = true), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
    }

    @Test fun aStepOnTheComputerIsKnownByItsServerAndReadByItsTitle() {
        val look = step("查看当前浏览器", "await cua.getState();")
        val act = step("连接 Edge 优惠检查页面", "let checkoutBrowser = await cua.getBrowser({id:'3'});", asText = true, browser = true)
        val untitled = step(null, "await app.click(157);")
        assertEquals(ComputerStep("查看当前浏览器", false, "await cua.getState();"), NativeActivityPresentation.computerStep(look))
        assertEquals("连接 Edge 优惠检查页面", NativeActivityPresentation.computerStep(act)!!.title)
        assertTrue("The result says the step was taken in a browser", NativeActivityPresentation.computerStep(act)!!.browser)
        assertFalse("What a step ran is not what tells where it ran", NativeActivityPresentation.computerStep(untitled)!!.browser)
        assertEquals("已使用电脑", NativeActivityPresentation.computerLabel(NativeActivityPresentation.computerStep(untitled)!!, ActivityStatus.Completed))
        assertEquals("正在使用浏览器", NativeActivityPresentation.computerLabel(ComputerStep("", true, ""), ActivityStatus.Running))
        // Another server's `js` with a title is not a step on the computer, whatever it was given.
        assertNull(NativeActivityPresentation.computerStep(step("查看当前浏览器", "await cua.getState();", server = "other_repl")))

        val summary = NativeActivityPresentation.summary(listOf(look, act, untitled))
        assertEquals(3, summary.computer); assertEquals(0, summary.tools)
        assertTrue(summary.onlyComputer)
        assertEquals("The run is headed by the latest step that has a title", "连接 Edge 优惠检查页面", summary.computerTitle)
        assertFalse(NativeActivityPresentation.summary(listOf(look, step("x", "y", server = "other_repl"))).onlyComputer)
    }

    @Test fun rowsShowTheTitleAndWhatWasRunOpensUnderIt() {
        val look = step("查看当前浏览器", "await cua.getState();", output = "## Computer Use")
        val failed = step("读取 Chrome 页面内容", "await app.getAXState();", status = "failed", output = "stopped")
        content { listOf(look, failed).forEach { item -> key(item.key) {
            NativeActivityTrace(TranscriptRow("trace:${item.key}", TranscriptKind.Activity, listOf(item), false), "computer-test", false, {}, {})
        } } }
        await("查看当前浏览器"); await("读取 Chrome 页面内容")
        compose.onNodeWithText("cua_repl", substring = true).assertDoesNotExist()
        compose.onNodeWithText("已调用", substring = true).assertDoesNotExist()
        compose.onNodeWithTag("activity-toggle:${look.key}").performClick()
        repeat(20) { advance() }
        compose.onNodeWithTag("computer-code:${look.key}", useUnmergedTree = true).assertTextEquals("await cua.getState();")
        compose.onNodeWithText("## Computer Use").assertIsDisplayed()
        compose.onNodeWithText("电脑操控").assertIsDisplayed()
    }

    @Test fun aFoldedRunIsHeadedByTheStepItGotToAndEachKindOfStepHasItsOwnMark() {
        val steps = listOf(step("检查 Edge 当前连接", "await cua.getState();"), step("寻找用户指定的 Edge 连接", "await cua.listWindows();"),
            step("连接 Edge 优惠检查页面", "let checkoutBrowser = await cua.getBrowser({id:'3'});", browser = true))
        val act = steps.last()
        content {
            NativeActivityTrace(TranscriptRow("trace:run", TranscriptKind.Activity, steps, true), "computer-test", false, {}, {})
            NativeActivityTrace(TranscriptRow("trace:${act.key}", TranscriptKind.Activity, listOf(act), false), "computer-test", false, {}, {})
            Box(Modifier.size(16.dp).testTag("expected-pointer")) { NativeActivityIcon(PocketIcons.PointerFrame, false, Pocket.colors.inkMuted.copy(alpha = .85f)) }
        }
        // Both the folded run's heading and the step's own row are worked out off the main thread.
        compose.waitUntil(10_000) {
            advance(); compose.onAllNodes(hasText("连接 Edge 优惠检查页面", substring = true), useUnmergedTree = true).fetchSemanticsNodes().size == 2
        }
        compose.onNodeWithTag("activity-group-toggle:trace:run").assertTextContains("连接 Edge 优惠检查页面", substring = true)
        compose.onNodeWithText("个工具", substring = true).assertDoesNotExist()
        assertNotNull("The pointer has something to do while its step runs", ToolGlyphs.working(PocketIcons.PointerFrame))
        val line = compose.onNodeWithTag("activity-toggle:${act.key}").fetchSemanticsNode().boundsInRoot
        val expected = compose.onNodeWithTag("expected-pointer").fetchSemanticsNode().boundsInRoot
        val actual = Rect(line.left + 4 * density, line.center.y - 8 * density, line.left + 20 * density, line.center.y + 8 * density)
        val bitmap = compose.runOnIdle { Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888).also { view.draw(android.graphics.Canvas(it)) } }
        fun pixels(bounds: Rect): IntArray {
            val w = bounds.width.roundToInt(); val h = bounds.height.roundToInt()
            return IntArray(w * h).also { bitmap.getPixels(it, 0, w, bounds.left.roundToInt(), bounds.top.roundToInt(), w, h) }
        }
        try {
            java.io.File("build/reports/codex-app/computer-use.png").also { it.parentFile.mkdirs() }.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
            // The same glyph at another place on the page: its edges may fall a shade apart, its shape may not.
            val wanted = pixels(expected); val drawn = pixels(actual)
            val apart = wanted.indices.count { i -> kotlin.math.abs((wanted[i] and 0xff) - (drawn[i] and 0xff)) > 24 }
            assertTrue("A step in a browser draws the pointer in its frame ($apart of ${wanted.size} apart)", apart <= wanted.size / 100)
            assertTrue("The mark is drawn at all", wanted.any { (it and 0xff) < 200 })
        } finally { bitmap.recycle() }
    }
}
