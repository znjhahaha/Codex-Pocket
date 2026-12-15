package dev.codexpocket.app.ui

import android.graphics.Bitmap
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.PocketLanguage
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import java.io.File
import org.junit.*
import org.junit.Assert.*
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w360dp-h800dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class PersistentEffortUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    @After fun reset() = PocketLanguage.choose(PocketLanguage.System)
    private fun frames(n: Int) = repeat(n) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }
    private fun shot(name: String): Bitmap {
        val bounds = compose.onNodeWithTag("fixture").fetchSemanticsNode().boundsInRoot
        return compose.runOnIdle {
            val view = compose.activity.window.decorView
            val bitmap = Bitmap.createBitmap(bounds.width.toInt(), bounds.height.toInt(), Bitmap.Config.ARGB_8888)
            view.draw(android.graphics.Canvas(bitmap))
            val out = File("build/reports/kit/persistent-$name.png")
            out.parentFile!!.mkdirs()
            out.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
            bitmap
        }
    }

    @Test fun theLastStopMovesOnlyWhenMotionIsEnabledAndCanBeLeft() {
        val m = NativeModel("a","gpt-6.3-astra","GPT-6.3 Astra","",listOf("low","medium","high","xhigh","max","persistent"),"low",true,true)
        val chat = ChatEntity(ThreadKey("pc","store","chat"), "r", "cli", "Test", "", "", 0, "idle", false)
        var state by mutableStateOf(PocketState(paired = true, online = true, selected = chat, models = listOf(m), model = m.model, effort = "max"))
        var motion by mutableStateOf(true)
        compose.mainClock.autoAdvance = false
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme(if (motion) "light" else "dark") {
                CompositionLocalProvider(LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, motion)) {
                    Column(Modifier.fillMaxWidth().testTag("fixture").background(Pocket.colors.bg).padding(20.dp)) {
                        PSurface(Modifier.fillMaxWidth(), shape = PocketRadii.card, color = Pocket.colors.surface) {
                            ModelSheet(state, { _, _ -> }, {}, onEffort = { _, value -> state = state.copy(effort = value) })
                        }
                        Spacer(Modifier.height(8.dp))
                        ComposerModelChip(m.name, LocalContext.current.effortLabel(state.effort!!), false, 0f, m.name,
                            persistent = state.effort == PersistentEffort, onClick = {})
                    }
                }
            }
        } }
        frames(24)
        val track = compose.onNodeWithTag("effort-track")
        track.performTouchInput { click(centerRight) }
        frames(32)
        assertEquals("persistent", state.effort)
        track.assert(SemanticsMatcher.expectValue(SemanticsProperties.StateDescription, "持续"))
        compose.onNodeWithTag("effort-title", true).assertTextEquals("持续")
        val first = shot("light")
        frames(15)
        assertFalse(first.sameAs(shot("moving")))
        compose.runOnIdle { motion = false; PocketLanguage.choose(PocketLanguage.English) }
        frames(35)
        compose.onNodeWithTag("effort-title", true).assertTextEquals("Persistent")
        val still = shot("dark")
        frames(15)
        assertTrue(still.sameAs(shot("still")))
        track.performTouchInput { swipeLeft() }
        frames(8)
        assertEquals("low", state.effort)
        track.performSemanticsAction(SemanticsActions.SetProgress) { it(5f) }
        frames(8)
        assertEquals("persistent", state.effort)
    }
}
