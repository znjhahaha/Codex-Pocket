package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w360dp-h720dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class ConnectionCalmTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()

    @Test fun aStepThatPassesByItselfIsNotMentioned() {
        assertNull(calmSyncLabel("正在读取会话", 0))
        assertNull(calmSyncLabel("离线", 0))
        assertNull(calmSyncLabel(null, 2))
    }

    @Test fun workInProgressIsAMarkBeforeItIsWords() {
        for (step in listOf("正在读取会话", "正在检查会话", "正在恢复会话", "连接中")) {
            assertEquals(CalmSyncLabel(step, quiet = true), calmSyncLabel(step, 1))
            assertEquals(CalmSyncLabel(step, quiet = false), calmSyncLabel(step, 2))
        }
        // A state that has stopped is named as soon as it has lasted.
        assertEquals(CalmSyncLabel("离线", quiet = false), calmSyncLabel("离线", 1))
        assertEquals(CalmSyncLabel("会话读取失败", quiet = false), calmSyncLabel("会话读取失败", 1))
    }

    private fun frames(millis: Long) = repeat((millis / 16).toInt() + 1) { compose.mainClock.advanceTimeByFrame(); compose.waitForIdle() }

    @Test fun theLabelWaitsThenIsAMarkThenIsSpokenAndStartsAgainOnlyAfterSilence() {
        compose.mainClock.autoAdvance = false
        var label by mutableStateOf<String?>(null)
        var shown: CalmSyncLabel? = null
        compose.activity.runOnUiThread { compose.activity.setContent { shown = rememberCalmSyncLabel(label) } }
        frames(64)
        compose.runOnIdle { label = "正在读取会话" }
        frames(ConnectionCalm.HoldMillis - 200)
        assertNull("a read that ends within the hold is never mentioned", shown)
        frames(400)
        assertEquals(CalmSyncLabel("正在读取会话", quiet = true), shown)
        // One step handing over to the next keeps the clock: the reader is not shown a second wait.
        compose.runOnIdle { label = "正在检查会话" }
        frames(64)
        assertEquals(CalmSyncLabel("正在检查会话", quiet = true), shown)
        frames(ConnectionCalm.SpokenMillis)
        assertEquals(CalmSyncLabel("正在检查会话", quiet = false), shown)
        compose.runOnIdle { label = null }
        frames(64)
        assertNull(shown)
        compose.runOnIdle { label = "正在读取会话" }
        frames(64)
        assertNull("after silence the hold applies again", shown)
    }

    @Test fun lingeringIsTrueOnlyAfterTheConditionHasHeldWithoutABreak() {
        compose.mainClock.autoAdvance = false
        var offline by mutableStateOf(true)
        var lingering = false
        compose.activity.runOnUiThread { compose.activity.setContent { lingering = rememberLingering(offline, 2_000) } }
        frames(1_500)
        assertFalse(lingering)
        compose.runOnIdle { offline = false }
        frames(64)
        compose.runOnIdle { offline = true }
        frames(1_500)
        assertFalse("a break starts the wait again", lingering)
        frames(700)
        assertTrue(lingering)
        compose.runOnIdle { offline = false }
        frames(32)
        assertFalse(lingering)
    }
}
