package dev.codexpocket.app.ui

import android.graphics.Bitmap
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.unit.dp
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.kyant.backdrop.backdrops.layerBackdrop
import com.kyant.backdrop.backdrops.rememberLayerBackdrop
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.MentionedFile
import dev.codexpocket.app.ui.kit.*
import kotlinx.coroutines.CompletableDeferred
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.UUID

/** Real pixels, delayed local PNG delivery and recycled rows in the isolated QA app. */
@RunWith(AndroidJUnit4::class)
class ImageDeckRenderingDeviceTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()

    @Test fun delayedThumbnailsPaintWithoutOpeningViewerAndSurviveScroll() = exercise(openBeforeDelivery = true)
    @Test fun foldedThumbnailsPaintThenExpandWithoutOpeningViewer() = exercise(openBeforeDelivery = false)

    private fun exercise(openBeforeDelivery: Boolean) {
        check(InstrumentationRegistry.getInstrumentation().targetContext.packageName.endsWith(".qa"))
        val gate = CompletableDeferred<Unit>()
        val colors = listOf(0xffff0022.toInt(), 0xff00bb44.toInt())
        val files = colors.map { color ->
            File(compose.activity.cacheDir, "deck-pixels-${UUID.randomUUID()}.png").also { file ->
                val bitmap = Bitmap.createBitmap(400, 400, Bitmap.Config.ARGB_8888)
                bitmap.eraseColor(color)
                file.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
                bitmap.recycle()
            }
        }
        val images = files.mapIndexed { index, file -> MentionedFile("pixel-$index", file.path, true) }
        val source = DesktopImageSource { path -> gate.await(); File(path) }
        compose.mainClock.autoAdvance = false
        try {
            compose.activity.runOnUiThread { compose.activity.setContent {
                PocketTheme("light") {
                    CompositionLocalProvider(LocalDesktopImages provides source,
                        LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, true)) {
                        PFrame(header = { PGlassBar("图片回归", onBack = {}) }) { padding ->
                            val backdrop = rememberLayerBackdrop { drawRect(Color.White); drawContent() }
                            Box(Modifier.fillMaxSize()) {
                                LazyColumn(Modifier.fillMaxSize().background(Color.White).layerBackdrop(backdrop).testTag("pixels-list"),
                                    contentPadding = padding) {
                                    item(key = "images") {
                                        Column(Modifier.fillMaxWidth().graphicsLayer { alpha = 1f }.padding(start = 48.dp)) {
                                            ImageGrid(images, alignEnd = true, Modifier.width(340.dp))
                                        }
                                    }
                                    items(40) { Box(Modifier.fillMaxWidth().height(100.dp)) }
                                }
                                PocketGlassSurface(Modifier.align(androidx.compose.ui.Alignment.BottomCenter).fillMaxWidth().height(64.dp),
                                    backdrop = backdrop) { PText("图片显示测试") }
                            }
                        }
                    }
                }
            } }
            frames(8)
            if (openBeforeDelivery) {
                compose.onNodeWithTag("image-deck-toggle").performClick()
                frames(20)
            }
            gate.complete(Unit)
            // IO is real: allow decode to complete, then advance the appearance clock.
            compose.waitUntil(10_000) {
                frames(2)
                compose.onAllNodesWithContentDescription("pixel-0", useUnmergedTree = true).fetchSemanticsNodes().size > 1
            }
            frames(24)
            if (!openBeforeDelivery) {
                assertColors("initially-folded", colors.take(1))
                compose.onNodeWithTag("image-deck-toggle").performClick()
                frames(20)
            }
            assertColors("expanded-before-viewer", colors)
            compose.onNodeWithTag("image-deck-toggle").performClick()
            frames(28)
            assertColors("collapsed-before-viewer", colors.take(1))
            compose.onNodeWithTag("pixels-list").performScrollToIndex(20)
            frames(4)
            compose.onNodeWithTag("pixels-list").performScrollToIndex(0)
            frames(24)
            assertColors("returned-before-viewer", colors.take(1))
            compose.onNodeWithTag("image-deck-toggle").performClick()
            frames(24)
            assertColors("returned-expanded-before-viewer", colors)
            compose.onNodeWithContentDescription("pixel-1").performClick()
            frames(24)
            compose.onNodeWithText("2 / 2").assertIsDisplayed()
            compose.onNodeWithContentDescription("关闭").performClick()
            frames(8)
            assertColors("after-viewer", colors)
        } finally {
            gate.complete(Unit)
            compose.mainClock.autoAdvance = true
            files.forEach { it.delete() }
        }
    }

    private fun frames(count: Int) = repeat(count) {
        compose.mainClock.advanceTimeByFrame()
        compose.waitForIdle()
    }

    private fun assertColors(name: String, colors: List<Int>) {
        val bitmap = compose.onRoot().captureToImage().asAndroidBitmap()
        val target = File(compose.activity.getExternalFilesDir(null), "image-deck-$name.png")
        target.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        val pixels = IntArray(bitmap.width * bitmap.height)
        bitmap.getPixels(pixels, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height)
        colors.forEach { color ->
            val count = pixels.count { it == color }
            assertTrue("$name: image ${color.toUInt().toString(16)} has only $count visible pixels", count > 1000)
        }
    }
}
