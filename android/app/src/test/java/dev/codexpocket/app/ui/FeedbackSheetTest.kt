package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.PocketState
import dev.codexpocket.app.data.RuntimeInfo
import dev.codexpocket.app.ui.kit.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** A report says which versions it came from and nothing about the person's computer or conversations. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class FeedbackSheetTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private val runtime = RuntimeInfo("desktop-1", "desktop", "0.172.0", "store-secret", true, setOf("thread-secret"), null,
        bridgeVersion = "1.0.10", helperVersion = "1.0.10")
    private val state = PocketState(paired = true, online = true, computerName = "KITCHEN-PC", computerId = "computer-secret", runtimes = listOf(runtime))

    private fun report(s: PocketState = state) = feedbackReport("1.0.10", 100, "development", "15", 35, "Maker Model", "zh-CN", s.paired, s.online, s.runtimes)

    @Test fun theReportNamesVersionsAndNothingThatIdentifiesTheComputer() {
        val text = report()
        assertTrue(text, text.startsWith("App: 1.0.10 (100), build development\nAndroid: 15 (API 35), Maker Model\nLocale: zh-CN\nComputer: online\n"))
        assertTrue(text, text.endsWith("Runtime: desktop, Codex 0.172.0, Pocket 1.0.10, bridge 1.0.10, online"))
        listOf("KITCHEN-PC", "computer-secret", "store-secret", "thread-secret", "desktop-1").forEach { assertFalse(it, it in text) }
    }

    @Test fun anUnpairedOrUnreachableComputerIsSaidPlainly() {
        assertTrue("Computer: not paired" in report(PocketState()))
        assertTrue("Computer: offline" in report(state.copy(online = false)))
        assertTrue("Pocket ?, bridge -, offline" in report(state.copy(runtimes = listOf(runtime.copy(online = false, helperVersion = null, bridgeVersion = null)))))
    }

    @Test fun theLinkOpensANewIssueWithTheReportInItsBody() {
        val url = feedbackUrl(report())
        assertTrue(url, url.startsWith("https://github.com/znjhahaha/Codex-Pocket/issues/new?body="))
        val body = android.net.Uri.parse(url).getQueryParameter("body").orEmpty()
        assertTrue(body, "Steps to reproduce" in body && report() in body)
        assertFalse(' ' in url || '\n' in url)
    }

    @Test fun theRowOpensASheetThatShowsWhatWillBeSentAndCopiesIt() {
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme("light") { CompositionLocalProvider(LocalPocketGlass provides false,
                LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) { PocketOverlayHost { FeedbackRow(state) } } }
        } }
        compose.waitForIdle()
        compose.onNodeWithTag("feedback-report").assertDoesNotExist()
        compose.onNodeWithText("反馈问题").performClick()
        compose.waitForIdle()
        compose.onNodeWithTag("feedback-report").assertTextContains("Computer: online", substring = true)
        compose.onNodeWithText("复制信息").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("已复制").assertExists()
        compose.onNodeWithTag("feedback-open").assertHasClickAction()
    }
}
