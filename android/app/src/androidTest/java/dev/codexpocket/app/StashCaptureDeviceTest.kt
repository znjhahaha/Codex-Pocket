package dev.codexpocket.app

import android.app.ActivityOptions
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import androidx.core.content.FileProvider
import androidx.compose.ui.test.*
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.codexpocket.app.data.StashService
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Opt-in QA-package checks of the real capture activity. Never sends a model request. */
@RunWith(AndroidJUnit4::class)
class StashCaptureDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()
    private val instrumentation get() = InstrumentationRegistry.getInstrumentation()
    private lateinit var stash: StashService

    @Before fun prepare() {
        assumeTrue(InstrumentationRegistry.getArguments().getString("pocketStashFixture") == "true")
        assumeTrue(instrumentation.targetContext.packageName.startsWith("dev.codexpocket.app.qa"))
        stash = (instrumentation.targetContext.applicationContext as PocketApplication).stash
        runBlocking { stash.store.loaded.first { it } }
        compose.mainClock.autoAdvance = false
    }

    private fun settle() { repeat(30) { compose.mainClock.advanceTimeByFrame(); compose.waitForIdle() } }

    private fun capture(text: String, sharedImage: Uri? = null, check: (ActivityScenario<StashCaptureActivity>, Int) -> Unit) {
        val first = stash.store.settings.value.next
        val intent = Intent(instrumentation.targetContext, StashCaptureActivity::class.java)
            .setAction(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (sharedImage != null) intent.setType("image/png").putExtra(Intent.EXTRA_STREAM, sharedImage)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        val display = InstrumentationRegistry.getArguments().getString("displayId")?.toIntOrNull() ?: 0
        val options = ActivityOptions.makeBasic().setLaunchDisplayId(display).toBundle()
        try {
            ActivityScenario.launch<StashCaptureActivity>(intent, options).use { scenario ->
                settle()
                compose.waitUntil(5_000) { stash.store.settings.value.next > first }
                compose.onNodeWithTag("stash-capture-body").assertIsDisplayed()
                check(scenario, first)
            }
        } finally {
            runBlocking {
                // Only the numbers reserved by this serial fixture, never pre-existing notes.
                (first until stash.store.settings.value.next).toList().asReversed().forEach { stash.store.discard(it) }
            }
        }
    }

    @Test fun sharedTextAndEditsAreSavedOnceOnDone() = capture("QA_STASH_shared") { _, id ->
        compose.onNodeWithTag("stash-capture-body").assertTextEquals("QA_STASH_shared")
        compose.onNodeWithTag("stash-capture-body").performTextReplacement("QA_STASH_shared edited")
        compose.onNodeWithText("完成").performClick()
        compose.waitUntil(5_000) { stash.store.note(id)?.body == "QA_STASH_shared edited" }
        assertEquals(id + 1, stash.store.settings.value.next)
    }

    @Test fun recreationPreservesDraftTextSelectionAndNumber() = capture("QA_STASH_original") { scenario, id ->
        compose.onNodeWithTag("stash-capture-body").performTextReplacement("QA_STASH_edited before recreation")
        settle()
        compose.onNodeWithTag("stash-capture-body").performTextInputSelection(TextRange(3, 9))
        settle()
        compose.onNodeWithTag("stash-capture-body").assertTextEquals("QA_STASH_edited before recreation")
        scenario.recreate()
        settle()
        compose.onNodeWithTag("stash-capture-body").assertTextEquals("QA_STASH_edited before recreation")
        compose.onNodeWithTag("stash-capture-body").assert(SemanticsMatcher.expectValue(SemanticsProperties.TextSelectionRange, TextRange(3, 9)))
        assertEquals("Recreation keeps the same draft number", id + 1, stash.store.settings.value.next)
        compose.onNodeWithText("完成").performClick()
        compose.waitUntil(5_000) { stash.store.note(id)?.body == "QA_STASH_edited before recreation" }
    }

    @Test fun backSavesTheCaptureInsteadOfDroppingIt() = capture("QA_STASH_back") { scenario, id ->
        compose.onNodeWithTag("stash-capture-body").performTextReplacement("QA_STASH_saved by back")
        scenario.onActivity { it.onBackPressedDispatcher.onBackPressed() }
        compose.waitUntil(5_000) { stash.store.note(id)?.body == "QA_STASH_saved by back" }
    }

    @Test fun recreationKeepsSharedImageWithoutImportingItTwice() {
        val context = instrumentation.targetContext
        val folder = File(context.cacheDir, "capture").apply { mkdirs() }
        val image = File.createTempFile("stash-fixture-", ".png", folder)
        try {
            val bitmap = Bitmap.createBitmap(2, 2, Bitmap.Config.ARGB_8888)
            image.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
            bitmap.recycle()
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", image)
            capture("QA_STASH_image", uri) { scenario, id ->
                compose.waitUntil(5_000) {
                    compose.onNodeWithTag("stash-capture-body").fetchSemanticsNode().config[SemanticsProperties.EditableText].text.contains("]($id/")
                }
                val before = compose.onNodeWithTag("stash-capture-body").fetchSemanticsNode().config[SemanticsProperties.EditableText].text
                scenario.recreate()
                settle()
                compose.onNodeWithTag("stash-capture-body").assertTextEquals(before)
                assertEquals(1, File(stash.store.root, id.toString()).listFiles().orEmpty().size)
                compose.onNodeWithText("完成").performClick()
                compose.waitUntil(5_000) { stash.store.note(id)?.body == before.trim('\n') }
            }
        } finally { image.delete() }
    }

    @Test fun emptyCaptureReturnsItsNumberOnBack() = capture("") { scenario, id ->
        scenario.onActivity { it.onBackPressedDispatcher.onBackPressed() }
        compose.waitUntil(5_000) { stash.store.settings.value.next == id }
        assertNull(stash.store.note(id))
    }
}
