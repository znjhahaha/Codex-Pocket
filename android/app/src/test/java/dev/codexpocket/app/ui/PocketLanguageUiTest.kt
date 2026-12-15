package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.PocketLanguage
import dev.codexpocket.app.R
import dev.codexpocket.app.ui.kit.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The app in another language: its own words change where they are drawn, at once, and someone else's do not. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w360dp-h800dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class PocketLanguageUiTest {
    /** Set before the activity is made: the language it is given as it starts, as on a phone where it was chosen earlier. */
    @get:Rule(order = 0) val earlier = org.junit.rules.TestRule { base, description ->
        object : org.junit.runners.model.Statement() {
            override fun evaluate() {
                if (description.methodName == "followingTheSystemAgainAfterTheAppStartedInEnglishSpeaksTheSystemsLanguage") PocketLanguage.choose(PocketLanguage.English)
                base.evaluate()
            }
        }
    }
    @get:Rule(order = 1) val compose = createAndroidComposeRule<MainActivity>()
    @After fun asItWas() = PocketLanguage.choose(PocketLanguage.System)

    private fun content(block: @Composable () -> Unit) {
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") {
            CompositionLocalProvider(LocalPocketGlass provides false) { PocketBackdrop { block() } }
        } } }
        compose.waitForIdle()
    }
    private fun holdsChinese(text: String) = text.any { it in '\u3400'..'\u9fff' }
    /** Everything said on screen, to the eye or to a screen reader. */
    private fun said(): List<String> = compose.onAllNodes(SemanticsMatcher("anything") { true }, useUnmergedTree = true).fetchSemanticsNodes().flatMap { node ->
        node.config.getOrNull(SemanticsProperties.Text).orEmpty().map { it.text } + node.config.getOrNull(SemanticsProperties.ContentDescription).orEmpty() +
            listOfNotNull(node.config.getOrNull(SemanticsProperties.StateDescription))
    }

    @Test fun wordsFromTheSourcesFromTheResourcesAndForAScreenReaderAllChangeAtOnceAndChangeBack() {
        content {
            Column {
                PText("重新连接", Modifier.testTag("source"))
                PText(stringResource(R.string.cancel), Modifier.testTag("resource"))
                PText(LocalContext.current.getString(R.string.welcome_connected, "ZNJROG"), Modifier.testTag("formatted"))
                PText("已连接 · 2 个会话运行中", Modifier.testTag("joined"))
                PIconButton(PocketIcons.Close, "关闭", {}, Modifier.testTag("icon"))
                PButton("保存", {}, Modifier.testTag("button"))
                // A title someone gave their conversation, and their own message, are theirs.
                PText("继续", Modifier.testTag("title"), translate = false)
                PText("帮我看看这个报错", Modifier.testTag("message"))
            }
        }
        fun text(tag: String) = compose.onNodeWithTag(tag, useUnmergedTree = true).fetchSemanticsNode().config.getOrNull(SemanticsProperties.Text)?.joinToString("") { it.text }
            ?: compose.onNodeWithTag(tag).fetchSemanticsNode().config[SemanticsProperties.Text].joinToString("") { it.text }
        assertEquals(listOf("重新连接", "取消", "已连接 ZNJROG。选择一段对话，或开始新的工作。", "已连接 · 2 个会话运行中"), listOf("source", "resource", "formatted", "joined").map(::text))
        compose.onNodeWithTag("icon").assertContentDescriptionEquals("关闭")

        compose.runOnIdle { PocketLanguage.choose(PocketLanguage.English) }
        compose.waitForIdle()
        assertEquals(listOf("Reconnect", "Cancel", "Connected to ZNJROG. Choose a conversation, or start new work.", "Connected · 2 conversations running"),
            listOf("source", "resource", "formatted", "joined").map(::text))
        compose.onNodeWithTag("icon").assertContentDescriptionEquals("Close")
        compose.onNodeWithTag("button").assertTextEquals("Save")
        assertEquals("继续", text("title"))
        assertEquals("帮我看看这个报错", text("message"))

        compose.runOnIdle { PocketLanguage.choose(PocketLanguage.Chinese) }
        compose.waitForIdle()
        assertEquals(listOf("重新连接", "取消"), listOf("source", "resource").map(::text))
        compose.onNodeWithTag("icon").assertContentDescriptionEquals("关闭")
    }

    @Test fun followingTheSystemAgainAfterTheAppStartedInEnglishSpeaksTheSystemsLanguage() {
        // The activity was given English resources as it started. Its own configuration says English from then on,
        // so the system's language has to be asked of the system.
        assertEquals("Cancel", compose.activity.getString(R.string.cancel))
        content { Column { PText("重新连接", Modifier.testTag("source")); PText(stringResource(R.string.cancel), Modifier.testTag("resource")) } }
        fun text(tag: String) = compose.onNodeWithTag(tag, useUnmergedTree = true).fetchSemanticsNode().config[SemanticsProperties.Text].joinToString("") { it.text }
        assertEquals(listOf("Reconnect", "Cancel"), listOf("source", "resource").map(::text))
        compose.runOnIdle { PocketLanguage.choose(PocketLanguage.System) }
        compose.waitForIdle()
        assertEquals(listOf("重新连接", "取消"), listOf("source", "resource").map(::text))
    }

    @Test fun theSettingsPagesAreNamedInEnglishAndTheChoiceIsRemembered() {
        compose.runOnIdle { PocketLanguage.choose(PocketLanguage.English) }
        content { SettingsPageLayout { page -> Text(page.name) } }
        compose.onNodeWithTag("settings-tab:Connection").assertTextContains("Computer")
        compose.onNodeWithTag("settings-tab:Extensions").assertTextContains("Usage")
        compose.onNodeWithTag("settings-tab:App").assertTextContains("App settings")
        assertEquals("Nothing on the page is still in Chinese", emptyList<String>(), said().filter(::holdsChinese))
        assertEquals(PocketLanguage.English, compose.activity.getSharedPreferences("settings", 0).getString("language", null))
        assertEquals(PocketLanguage.English, PocketLanguage.choice)
        // The application's own words (a notification, an error from the repository) follow it too.
        assertEquals("Cancel", PocketLanguage.localized(compose.activity.applicationContext).getString(R.string.cancel))
        compose.runOnIdle { PocketLanguage.choose(PocketLanguage.System) }
        assertEquals("取消", PocketLanguage.localized(compose.activity.applicationContext).getString(R.string.cancel))
    }
}
