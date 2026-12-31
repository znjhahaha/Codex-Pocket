package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.onAllNodesWithTag
import dev.codexpocket.app.MainActivity
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The goal a conversation works towards, shown under its header while there is one, paused or not, and opening it on a tap. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
class ConversationGoalStripUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()

    private fun show(goal: JsonObject?, onOpen: (() -> Unit)? = null) {
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") { ConversationGoalStrip(goal, onOpen) } } }
        compose.waitForIdle()
    }

    @Test fun nothingIsShownWithoutAGoal() {
        show(null)
        compose.onAllNodesWithTag("conversation-goal").assertCountEquals(0)
        show(buildJsonObject { put("objective", "  "); put("status", "active") })
        compose.onAllNodesWithTag("conversation-goal").assertCountEquals(0)
    }

    @Test fun showsTheObjectiveAndOpensItOnATap() {
        var taps = 0
        show(buildJsonObject { put("objective", "把登录页修好"); put("status", "active") }) { taps++ }
        compose.onNodeWithTag("conversation-goal").assertIsDisplayed()
        compose.onNodeWithText("把登录页修好").assertIsDisplayed()
        compose.onNodeWithText("已暂停").assertDoesNotExist()
        compose.onNodeWithTag("conversation-goal").performClick()
        assertEquals(1, taps)
    }

    @Test fun aPausedGoalSaysSo() {
        show(buildJsonObject { put("objective", "把登录页修好"); put("status", "paused") })
        compose.onNodeWithText("把登录页修好").assertIsDisplayed()
        compose.onNodeWithText("已暂停").assertIsDisplayed()
    }

    @Test fun aGoalThatArrivesLaterAppears() {
        var goal by mutableStateOf<JsonObject?>(null)
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") { ConversationGoalStrip(goal, null) } } }
        compose.waitForIdle()
        compose.onAllNodesWithTag("conversation-goal").assertCountEquals(0)
        compose.activity.runOnUiThread { goal = buildJsonObject { put("objective", "把登录页修好"); put("status", "active") } }
        compose.waitForIdle()
        compose.onNodeWithText("把登录页修好").assertIsDisplayed()
    }
}
