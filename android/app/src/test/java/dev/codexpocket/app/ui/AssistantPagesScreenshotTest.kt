package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.unit.Density
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Renders the assistant's pages (tasks, task detail, results, plans, memory, settings) to build/reports/assistant for review. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w360dp-h800dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class AssistantPagesScreenshotTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private lateinit var view: android.view.View
    private val fx = AssistantStageFixtures

    private fun render(name: String, theme: String, font: Float, state: AssistantUiState = fx.pages(), steps: () -> Unit) {
        compose.mainClock.autoAdvance = false
        // These pictures do not inspect traces. Robolectric retains every completed
        // Compose trace section until reset, otherwise the gallery exhausts its heap.
        compose.runOnIdle { org.robolectric.shadows.ShadowTrace.reset() }
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme(theme) {
            view = LocalView.current
            val density = LocalDensity.current
            CompositionLocalProvider(LocalPocketGlass provides false, LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false),
                LocalDensity provides Density(density.density, font)) {
                // A new key per picture: setContent keeps remembered state, and an open dialog would carry over.
                androidx.compose.runtime.key(name) {
                    PocketOverlayHost { AssistantScreen(state, fx.models, fx.runtimes, fx.workspaces, {}, { _, _ -> }, {}, nowMs = fx.At) }
                }
            }
        } } }
        compose.settleAssistantFrames()
        try {
            steps()
            compose.settleAssistantFrames()
        } finally {
            capture(name)
        }
    }

    private fun capture(name: String) {
        compose.runOnIdle {
            val bitmap = android.graphics.Bitmap.createBitmap(view.width, view.height, android.graphics.Bitmap.Config.ARGB_8888)
            view.draw(android.graphics.Canvas(bitmap))
            java.io.File("build/reports/assistant/$name.png").also { it.parentFile.mkdirs() }.outputStream().use {
                bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it)
            }
            bitmap.recycle()
        }
    }
    private fun scrollTo(tag: String) {
        val list = compose.onAllNodes(SemanticsMatcher.keyIsDefined(SemanticsActions.ScrollToIndex)).onFirst()
        list.performScrollToIndex(0)
        compose.settleAssistantFrames(4)
        repeat(40) {
            // Lazy items may already have semantics while still below the viewport.
            if (compose.onNodeWithTag(tag).isDisplayed()) {
                // performScrollTo synchronously waits for bring-into-view, which
                // cannot settle while this gallery's animation clock is frozen.
                val offset = compose.onNodeWithTag(tag).fetchSemanticsNode().boundsInRoot.center.y -
                    list.fetchSemanticsNode().boundsInRoot.center.y
                list.performSemanticsAction(SemanticsActions.ScrollBy) { it(0f, offset) }
                compose.settleAssistantFrames()
                compose.onNodeWithTag(tag).assertIsDisplayed()
                return
            }
            list.performSemanticsAction(SemanticsActions.ScrollBy) { it(0f, 300f) }
            compose.settleAssistantFrames(4)
        }
        error("Could not reveal $tag after 40 frame-stepped scrolls")
    }
    private fun openTask(id: String) { compose.openAssistantPage("Tasks"); scrollTo("assistant-work-open:$id"); compose.onNodeWithTag("assistant-work-open:$id").performClick(); compose.settleAssistantFrames() }

    private fun all(suffix: String, theme: String, font: Float) {
        fun shot(name: String, state: AssistantUiState = fx.pages(), steps: () -> Unit) = render("page-$name-$suffix", theme, font, state, steps)
        shot("tasks") { compose.openAssistantPage("Tasks") }
        shot("tasks-pending") { compose.openAssistantPage("Tasks"); compose.onNodeWithTag("assistant-tasks-pending").performClick() }
        shot("task-waiting") { openTask("docs"); compose.onNodeWithTag("assistant-task-detail-page:docs").assertIsDisplayed() }
        shot("work-brief") { compose.openAssistantWorkMenu("login"); compose.onNodeWithTag("assistant-work-brief:login").performClick() }
        shot("work-files") { compose.scrollAssistantChatTo("assistant-work-files:login").performClick() }
        shot("task-followup") { openTask("docs"); scrollTo("assistant-task-send:docs") }
        shot("work-retry-menu") { compose.openAssistantWorkMenu("report"); compose.onNodeWithText("重试",substring=false).assertIsDisplayed() }
        shot("task-unknown") { openTask("sync") }
        shot("task-stop-dialog", fx.running()) { compose.openAssistantWorkMenu("login"); compose.onNodeWithTag("assistant-job-stop:login").performClick() }
        shot("results") { compose.openAssistantPage("Artifacts") }
        shot("artifact-text") { compose.openAssistantPage("Artifacts") }
        shot("artifact-file") { compose.openAssistantPage("Artifacts"); compose.onNodeWithTag("assistant-delivery-next").performClick() }
        shot("artifact-menu") {
            compose.openAssistantPage("Artifacts")
            compose.onNodeWithTag("assistant-artifact-filter").performTextInput("登录超时修复说明")
            compose.settleAssistantFrames()
            compose.onNodeWithTag("assistant-artifact-more").performClick()
        }
        shot("plans") { compose.openAssistantPage("Plans") }
        shot("plans-history") { compose.openAssistantPage("Plans"); compose.onNodeWithTag("assistant-schedule-history:s").performClick() }
        shot("plan-create") { compose.openAssistantPage("Plans"); compose.onNodeWithTag("assistant-schedule-add").performClick() }
        shot("plan-create-choice") {
            compose.openAssistantPage("Plans"); compose.onNodeWithTag("assistant-schedule-add").performClick()
            compose.settleAssistantFrames()
            compose.onNodeWithTag("assistant-schedule-kind").performScrollTo().performClick()
        }
        shot("plan-edit") { compose.openAssistantPage("Plans"); scrollTo("assistant-schedule-edit:s2"); compose.onNodeWithTag("assistant-schedule-edit:s2").performClick() }
        shot("plan-delete") { compose.openAssistantPage("Plans"); scrollTo("assistant-schedule-delete:s"); compose.onNodeWithTag("assistant-schedule-delete:s").performClick() }
        shot("memory") { compose.openAssistantPage("Memory") }
        shot("memory-history") { compose.openAssistantPage("Memory"); compose.onNodeWithTag("assistant-memory-history").performClick() }
        shot("memory-edit") { compose.openAssistantPage("Memory"); scrollTo("assistant-memory-edit:m1"); compose.onNodeWithTag("assistant-memory-edit:m1").performClick() }
        shot("settings-top") { compose.openAssistantPage("Settings") }
        shot("settings-models") { compose.onNodeWithTag("assistant-model-open").performClick() }
        shot("settings-off-catalogue", fx.pages("retired-model")) { compose.onNodeWithTag("assistant-model-open").performClick() }
        shot("settings-bottom") { compose.openAssistantPage("Settings"); scrollTo("assistant-global-pause") }
        shot("settings-disabled", AssistantUiState(AssistantSnapshot(enabled = false), computerId = "pc")) { compose.openAssistantPage("Settings") }
        shot("tasks-empty", fx.idle()) { compose.openAssistantPage("Tasks") }
        shot("memory-empty", fx.idle()) { compose.openAssistantPage("Memory") }
    }

    @Test fun pagesLight() { all("light", "light", 1f); compose.onNodeWithTag("assistant-workspace").assertIsDisplayed() }
    @Test fun pagesDark() { all("dark", "dark", 1f); compose.onNodeWithTag("assistant-workspace").assertIsDisplayed() }
    @Test fun pagesNarrowLargeFont() { all("360dp-large-font", "dark", 1.4f); compose.onNodeWithTag("assistant-workspace").assertIsDisplayed() }
    @Test fun pagesNarrowLargeFontLight() { all("360dp-large-font-light", "light", 1.4f); compose.onNodeWithTag("assistant-workspace").assertIsDisplayed() }
}
