package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.AgentMode
import dev.codexpocket.app.data.CodexAgent
import dev.codexpocket.app.ui.kit.PocketLightColors
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The coding agents' own marks: every agent the app names has one, each is drawn inside its box in its own colour, it
 * moves only while its agent works and is back in its pose when the work is done, and Claude's gives way to the spark.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w360dp-h800dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class AgentMarkUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private lateinit var view: android.view.View
    private var preferences by mutableStateOf(PocketGlassPreferences(false, false, true))

    private fun content(block: @Composable () -> Unit) {
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") {
            view = LocalView.current
            CompositionLocalProvider(LocalPocketGlassPreferences provides preferences, LocalPocketGlass provides false) { block() }
        } } }
        compose.waitForIdle()
    }
    private fun region(tag: String): IntArray {
        val b = compose.onNodeWithTag(tag, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        return compose.runOnIdle {
            val bitmap = android.graphics.Bitmap.createBitmap(view.width, view.height, android.graphics.Bitmap.Config.ARGB_8888)
            view.draw(android.graphics.Canvas(bitmap))
            val width = b.right.toInt() - b.left.toInt(); val height = b.bottom.toInt() - b.top.toInt()
            IntArray(width * height).also { bitmap.getPixels(it, 0, width, b.left.toInt(), b.top.toInt(), width, height); bitmap.recycle() }
        }
    }
    private fun inked(pixels: IntArray) = pixels.count { it != pixels[0] }
    private fun differing(a: IntArray, b: IntArray) = a.indices.count { a[it] != b[it] }
    private fun frames(count: Int) = repeat(count) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }

    @Test fun everyAgentTheAppNamesHasItsOwnMark() {
        val named = listOf(CodexAgent, "claude", "gemini", "opencode", "qwen", "copilot", "cursor", "goose", "kiro", "antigravity", "kimi", "cline", "auggie")
        assertEquals(emptyList<String>(), named.filterNot(::agentHasMark))
        assertFalse(agentHasMark("someone-new")); assertFalse(agentHasMark(null))
        // Each outline parses, and lies inside the icon grid it was fitted to.
        for ((agent, shapes) in AgentMarkArt.byAgent) {
            assertTrue(agent, shapes.isNotEmpty())
            for (shape in shapes) {
                val box = shape.path.getBounds()
                assertTrue("$agent is drawn", box.width > 0f && box.height > 0f)
                // The box is of the outline's control points, which may lie a little outside the 20-unit square the outline was fitted to.
                assertTrue("$agent stays on the grid: $box", box.left >= 0f && box.top >= 0f && box.right <= 24f && box.bottom <= 24f)
            }
        }
        assertEquals(AgentLooks.Claude, AgentLooks.accent("claude"))
        assertNull("Codex's mark takes the ink it stands in", AgentLooks.accent(CodexAgent))
    }

    @Test fun aMarkIsDrawnInItsAgentsOwnColourAndAnUnknownAgentIsAProgram() {
        content { Row {
            PAgentMark("claude", Modifier.size(24.dp).testTag("claude"))
            PAgentMark(CodexAgent, Modifier.size(24.dp).testTag("codex"))
            PAgentMark("someone-new", Modifier.size(24.dp).testTag("unknown"), contentDescription = "Someone New")
            PAgentTag("claude", "Claude Code", Modifier.testTag("tag-known"))
            PAgentTag("someone-new", "Someone New", Modifier.testTag("tag-unknown"))
        } }
        val claude = region("claude")
        assertTrue("Claude's is Claude's orange", claude.count { it == AgentLooks.Claude.toArgb() } > 60)
        assertEquals("and no other ink", 0, claude.count { it == PocketLightColors.ink.toArgb() })
        assertTrue("Codex's is the ink of the page", region("codex").count { it == PocketLightColors.ink.toArgb() } > 60)
        assertTrue(inked(region("unknown")) > 20)
        compose.onNodeWithContentDescription("Someone New", useUnmergedTree = true).assertExists()
        // In a row there is room for a mark only: it is said aloud by name, and one without a mark keeps the name in words.
        compose.onNodeWithTag("tag-known", useUnmergedTree = true).assertContentDescriptionEquals("Claude Code")
        compose.onNode(hasText("Someone New") and hasAnyAncestor(hasTestTag("tag-unknown")), useUnmergedTree = true).assertExists()
    }

    @Test fun claudesMarkGivesWayToTheSparkWhileItWorksAndComesBackWhenItIsDone() {
        var working by mutableStateOf(false)
        compose.mainClock.autoAdvance = false
        content { Box(Modifier.padding(20.dp)) { PAgentMark("claude", Modifier.size(48.dp).testTag("mark"), working = working) } }
        frames(4)
        val rest = region("mark")
        frames(20)
        assertEquals("at rest it does not move", 0, differing(rest, region("mark")))
        compose.runOnIdle { working = true }
        frames(30)
        val early = region("mark")
        assertTrue("the spark is not the mark", differing(rest, early) > 200)
        assertTrue("and is still Claude's orange", early.count { it == AgentLooks.Claude.toArgb() } > 40)
        frames(24)
        assertTrue("it keeps opening and folding", differing(early, region("mark")) > 60)
        compose.runOnIdle { working = false }
        frames(140)
        assertEquals("done, the mark is back as it was", 0, differing(rest, region("mark")))
    }

    @Test fun aMarkAtWorkStandsStillWhenMotionIsOff() {
        preferences = PocketGlassPreferences(false, false, false)
        compose.mainClock.autoAdvance = false
        content { Row(Modifier.padding(20.dp)) {
            PAgentMark(CodexAgent, Modifier.size(48.dp).testTag("codex"), working = true)
            PAgentMark("gemini", Modifier.size(48.dp).testTag("gemini"), working = true)
        } }
        frames(6)
        val codex = region("codex"); val gemini = region("gemini")
        frames(40)
        assertEquals(0, differing(codex, region("codex"))); assertEquals(0, differing(gemini, region("gemini")))
    }

    @Test fun theOtherMarksMoveInTheirOwnWayWhileTheyWork() {
        compose.mainClock.autoAdvance = false
        content { Row(Modifier.padding(20.dp)) {
            for (agent in listOf(CodexAgent, "gemini", "qwen", "cursor")) PAgentMark(agent, Modifier.size(48.dp).testTag(agent), working = true)
        } }
        frames(4)
        val first = listOf(CodexAgent, "gemini", "qwen", "cursor").associateWith(::region)
        frames(30)
        for ((agent, before) in first) assertTrue("$agent moves", differing(before, region(agent)) > 40)
    }

    @Test fun aModeIsDrawnByWhatKindOfModeItIs() {
        fun icon(id: String, name: String = id) = agentModeIcon(AgentMode(id, name)).name
        // Claude Code's five, as it names them.
        assertEquals("ShieldCheck", icon("default", "Manual"))
        assertEquals("FilePen", icon("acceptEdits", "Accept edits"))
        assertEquals("Checklist", icon("plan", "Plan"))
        assertEquals("AutoAwesome", icon("auto", "Auto"))
        assertEquals("Lightning", icon("bypassPermissions", "Bypass permissions"))
        // Others' words for the same kinds.
        assertEquals("Lightning", icon("yolo", "YOLO")); assertEquals("FilePen", icon("autoEdit", "Auto Edit"))
        assertEquals("Checklist", icon("architect")); assertEquals("ShieldCheck", icon("ask")); assertEquals("Code", icon("code"))
        assertEquals("a mode that says nothing of itself is a setting", "Tune", icon("zen"))
    }

    @Test fun theWellTakesItsAgentsColourWhenChosen() {
        var chosen by mutableStateOf(false)
        content { Row(Modifier.padding(20.dp)) { PAgentWell("claude", chosen, Modifier.testTag("well")) } }
        // Claude's orange, thin (nothing lies under it here): the wash, not the mark itself, which is Claude's orange either way.
        fun washed(pixels: IntArray) = pixels.count { (it ushr 24) in 0x25..0x2d && (it shr 16 and 255) > 200 && (it and 255) < 120 }
        fun common(pixels: IntArray) = pixels.groupBy { it }.mapValues { it.value.size }.entries.sortedByDescending { it.value }.take(4)
            .joinToString { "%08x x%d".format(it.key, it.value) }
        val before = region("well")
        assertTrue("unchosen, the well is the page's: ${common(before)}", washed(before) < 40)
        compose.runOnIdle { chosen = true }
        compose.waitForIdle()
        val after = region("well")
        assertTrue("chosen, it is washed in Claude's orange: ${common(after)}", washed(after) > 2000)
    }
}
