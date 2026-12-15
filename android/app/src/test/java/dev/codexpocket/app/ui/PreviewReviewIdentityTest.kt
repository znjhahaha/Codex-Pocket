package dev.codexpocket.app.ui

import android.graphics.Canvas
import android.webkit.ValueCallback
import android.webkit.WebView
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import kotlinx.coroutines.*
import kotlinx.serialization.json.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class PreviewReviewIdentityTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private lateinit var session: PreviewSession
    private var fixture: WebView? = null

    @After fun stop() {
        compose.runOnUiThread { fixture?.destroy() }
        scope.cancel()
    }

    @Test fun reviewHandoffKeepsTheReviewedPageAndViewportAfterNavigation() {
        val entered = CompletableDeferred<Pair<String, ByteArray?>>()
        val gate = CompletableDeferred<PreviewEvaluation>()
        val sent = mutableListOf<Pair<String, ByteArray?>>()
        val link = PreviewLink(
            onDraft = { _, _ -> error("Expected direct send") },
            onSend = { text, pictures -> sent += text to pictures.singleOrNull() },
            evaluate = { page, picture, _ -> entered.complete(page to picture); gate.await() },
        )
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme("light") {
                CompositionLocalProvider(LocalPocketGlass provides false,
                    LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) {
                    PocketOverlayHost {
                        PreviewScreen(5173, { port ->
                            PreviewProxy(port, { method, _, _ ->
                                if (method == "preview/open") buildJsonObject {
                                    put("previewId", "p"); put("title", "Shop"); put("path", "/cart")
                                } else buildJsonObject {}
                            }, scope).also { it.open() }
                        }, onClose = {}, link = link) { s, _ ->
                            session = s
                            Box(Modifier.fillMaxSize().testTag("preview-page"))
                        }
                    }
                }
            }
        } }
        compose.waitUntil(10_000) { compose.onAllNodesWithTag("preview-page").fetchSemanticsNodes().isNotEmpty() }
        compose.runOnUiThread {
            fixture = object : WebView(compose.activity) {
                override fun evaluateJavascript(script: String, resultCallback: ValueCallback<String>?) {
                    resultCallback?.onReceiveValue("""{"viewportWidth":80,"viewportHeight":160,"pageWidth":80,"pageHeight":160}""")
                }
                override fun draw(canvas: Canvas) { canvas.drawColor(android.graphics.Color.BLUE) }
            }.apply {
                // An unattached shadow WebView has no layout pass; give the test double fixed pixel bounds.
                org.robolectric.util.ReflectionHelpers.setField(this, "mRight", 240)
                org.robolectric.util.ReflectionHelpers.setField(this, "mBottom", 480)
            }
            session.web = fixture
        }

        compose.onNodeWithTag("preview-evaluate").performClick()
        compose.waitUntil(5_000) { compose.onAllNodesWithTag("preview-review-start").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("preview-review-start").performClick()
        compose.waitUntil(5_000) { entered.isCompleted }
        val (asked, reviewedPicture) = runBlocking { entered.await() }
        assertTrue(asked, asked.startsWith("地址：localhost:5173/cart\n"))
        assertTrue(asked, "手机" in asked)
        println("REPRO evaluator screenshot bytes=${reviewedPicture?.size}; fixture pixels=${fixture?.width}x${fixture?.height}")

        compose.runOnUiThread {
            session.path = "/other"
            session.navigated()
            session.desktop = true
        }
        gate.complete(PreviewEvaluation("Checkout problem", listOf(
            PreviewIssue(1, PreviewIssue.Category.Layout, PreviewIssue.Severity.High, "Checkout button obscured", "Add space."),
        )))
        compose.waitUntil(5_000) { compose.onAllNodesWithTag("preview-issues").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("preview-issue-check-1").performClick()
        compose.onNodeWithTag("preview-review-send").performClick()
        compose.waitForIdle()

        val (actual, handoffPicture) = sent.single()
        val (width, height) = session.reviewViewport
        println("REPRO evaluate header: ${asked.lineSequence().take(2).joinToString(" | ")}")
        println("REPRO actual send:\n$actual")
        println("REPRO captured viewport=${width}x${height}; screenshot unchanged=${reviewedPicture?.contentEquals(handoffPicture)}")
        assertArrayEquals(reviewedPicture, handoffPicture)
        assertEquals(80 to 160, session.reviewViewport)
        assertTrue(actual, "Checkout button obscured" in actual)
        assertEquals("The handoff should refer to the page and mode that were reviewed",
            "我让 Codex 单独检查了预览 localhost:5173/cart（手机视口 80×160）",
            actual.substringBefore("，我认同"))
    }
}
