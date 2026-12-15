package dev.codexpocket.app.ui

import android.graphics.Bitmap
import android.util.Base64
import androidx.activity.compose.setContent
import androidx.compose.runtime.*
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.text.TextLayoutResult
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.*
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.ByteArrayOutputStream
import java.util.concurrent.CopyOnWriteArrayList

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class ViewedToolImagesTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()

    private fun jpeg(color: Int): ByteArray {
        val bitmap = Bitmap.createBitmap(32, 24, Bitmap.Config.ARGB_8888)
        return try {
            bitmap.eraseColor(color)
            ByteArrayOutputStream().use {
                check(bitmap.compress(Bitmap.CompressFormat.JPEG, 90, it))
                it.toByteArray()
            }
        } finally { bitmap.recycle() }
    }

    @Test fun lightThemeViewerCanRetryOneJpegAndShowAllThreeWithoutRefetchingItsNeighbors() {
        val bytes = listOf(android.graphics.Color.RED, android.graphics.Color.GREEN, android.graphics.Color.BLUE).map(::jpeg)
        checkGallery(bytes)
    }

    @Test fun recoveredExecGalleryOpensFromActivityAndSwipesThroughTheEnclosingCallsImages() {
        val photos = listOf(android.graphics.Color.RED, android.graphics.Color.GREEN, android.graphics.Color.BLUE).map(::jpeg)
        val call = "call-views"
        val refs = photos.map { bytes -> ToolMediaRef(java.util.UUID.randomUUID().toString().replace("-", ""),
            "history:store", "thread", "turn", call, "image/jpeg", bytes.size.toLong(), ToolMediaStatus.Ready) }
        val blocks = buildJsonArray {
            add(buildJsonObject { put("type", "text"); put("text", "Script completed") })
            refs.forEach { ref -> add(buildJsonObject {
                put("type", "image"); put("mediaId", ref.mediaId); put("runtimeId", ref.runtimeId)
                put("threadId", ref.threadId); put("turnId", ref.turnId); put("itemId", call)
                put("mimeType", ref.mimeType); put("byteLength", ref.byteLength); put("status", "ready")
            }) }
        }
        val raw = buildJsonObject {
            put("id", call); put("type", "functionCallOutput"); put("tool", "exec")
            put("output", blocks); put("toolOutputBlocks", blocks)
        }
        val ordinary = TimelineItem.from("turn", raw)
        assertEquals(ActivitySummary(tools = 1), NativeActivityPresentation.summary(listOf(ordinary)))
        val gallery = TimelineItem.from("turn", JsonObject(raw + ("pocketViewedImageGallery" to JsonPrimitive(true))))
        val other = TimelineItem.from("turn", buildJsonObject {
            put("id", "previous"); put("type", "functionCallOutput"); put("tool", "exec"); put("output", "Finished")
        })
        val row = TranscriptRow("run", TranscriptKind.Activity, listOf(other, gallery), completedTurn = true)
        val reads = CopyOnWriteArrayList<ToolMediaRef>()
        val source = ToolMediaImageSource { media, offset, cap ->
            reads.add(media)
            val bytes = photos[refs.indexOf(media)]
            val end = minOf(offset.toInt() + cap, bytes.size)
            ToolMediaChunk(media.mediaId, ToolMediaStatus.Ready, media.mimeType, bytes.size.toLong(), offset,
                end == bytes.size, Base64.encodeToString(bytes.copyOfRange(offset.toInt(), end), Base64.NO_WRAP))
        }
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme("light") { CompositionLocalProvider(LocalToolMediaImages provides source) {
                NativeActivityTrace(row, "test", false, {}, {})
            } }
        } }
        val summary = "查看了 3 张图像，调用了 1 个工具"
        compose.waitUntil(5_000) { compose.onAllNodesWithText(summary).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText(summary).performClick()
        compose.onNodeWithText("已查看 3 张图像").performClick()
        compose.onNodeWithText("Script completed").assertDoesNotExist()
        compose.onNodeWithText("展开 3").assertDoesNotExist()
        val thumbs = (1..3).map { compose.onNodeWithContentDescription("图片 $it").assertIsDisplayed().getUnclippedBoundsInRoot() }
        assertEquals(thumbs[0].top, thumbs[2].top)
        assertTrue(thumbs.zipWithNext().all { (a,b) -> a.right < b.left })
        compose.onNodeWithContentDescription("图片 3").performClick()
        compose.onNodeWithText("3 / 3").assertIsDisplayed()
        compose.onNodeWithContentDescription("关闭").performClick()
        compose.onNodeWithText("已查看 3 张图像").performClick()
        compose.onNodeWithContentDescription("图片 1").assertDoesNotExist()
        compose.onNodeWithText("已查看 3 张图像").performClick()
        compose.onNodeWithContentDescription("图片 1").performScrollTo().performClick()
        val viewer = compose.onNodeWithTag("image-viewer")
        for (page in 1..3) {
            if (page > 1) viewer.performTouchInput { swipeLeft() }
            compose.onNodeWithText("$page / 3").assertIsDisplayed()
            val image = hasContentDescription("图片 $page") and hasAnyAncestor(hasTestTag("image-viewer"))
            compose.waitUntil(5_000) { compose.onAllNodes(image, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty() }
            compose.onNode(image, useUnmergedTree = true).assertIsDisplayed()
        }
        assertEquals(refs.size, reads.size)
        assertEquals(refs.toSet(), reads.toSet())
    }

    private fun checkGallery(bytes: List<ByteArray>) {
        val ids = bytes.indices.map { java.util.UUID.randomUUID().toString().replace("-", "") }
        fun item(index: Int, failed: Boolean = false) = TimelineItem.from("turn", buildJsonObject {
            put("type", "imageView"); put("id", "view-$index"); put("path", "review-${index + 1}.jpg")
            put("toolOutputBlocks", buildJsonArray {
                add(buildJsonObject {
                    put("type", "image"); put("contentPart", 0); put("mediaId", if (failed) "" else ids[index])
                    put("runtimeId", "history:store"); put("connectionId", "persisted")
                    put("threadId", "thread"); put("turnId", "turn"); put("itemId", "view-$index")
                    put("mimeType", if (failed) "" else "image/jpeg"); put("byteLength", if (failed) 0 else bytes[index].size)
                    put("status", if (failed) "failed" else "ready")
                })
            })
        })
        var items by mutableStateOf(ids.indices.map { item(it, failed = it == 0) })
        val reads = CopyOnWriteArrayList<String>()
        val source = object : ToolMediaImageSource {
            override suspend fun read(media: ToolMediaRef, offset: Long, maxBytes: Int): ToolMediaChunk {
                val index = ids.indexOf(media.mediaId)
                reads.add(media.mediaId)
                check(media.itemId == "view-$index")
                val image = bytes[index]
                val end = minOf(offset.toInt() + maxBytes, image.size)
                return ToolMediaChunk(media.mediaId, ToolMediaStatus.Ready, "image/jpeg", image.size.toLong(), offset,
                    end == image.size, Base64.encodeToString(image.copyOfRange(offset.toInt(), end), Base64.NO_WRAP))
            }
            override suspend fun refresh(media: ToolMediaRef, manual: Boolean) {
                check(manual && media.itemId == "view-0")
                val renewed = checkNotNull(renewedMediaItem(items.first(), item(0), media))
                items = listOf(renewed) + items.drop(1)
            }
        }
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme("light") { CompositionLocalProvider(LocalToolMediaImages provides source) {
                NativeActivityTrace(TranscriptRow("views", TranscriptKind.Activity, items, completedTurn = true),
                    "test", false, {}, {})
            } }
        } }
        compose.onNodeWithTag("activity-group-toggle:views").performClick()
        fun open(index: Int) {
            compose.onNodeWithTag("activity-toggle:${items[index].key}").performScrollTo().performClick()
            compose.onNodeWithContentDescription("图片 1").performScrollTo().performClick()
        }
        open(0)
        val inViewer = hasAnyAncestor(hasTestTag("image-viewer"))
        val retry = compose.onNode(hasText("重试图片") and inViewer, useUnmergedTree = true)
        compose.waitUntil(10_000) { compose.onAllNodes(hasText("重试图片") and inViewer, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty() }
        val layouts = mutableListOf<TextLayoutResult>()
        retry.assertIsDisplayed().performSemanticsAction(SemanticsActions.GetTextLayoutResult) { assertTrue(it(layouts)) }
        val contrastAgainstBlack = (layouts.single().layoutInput.style.color.luminance() + .05f) / .05f
        assertTrue("Retry text against the black viewer: ${contrastAgainstBlack}:1", contrastAgainstBlack >= 4.5f)
        compose.onNode(hasTestTag("image-retry:") and inViewer, useUnmergedTree = true).performClick()
        for (index in ids.indices) {
            if (index != 0) {
                compose.onNodeWithContentDescription("关闭").performClick()
                compose.onNodeWithTag("activity-toggle:${items[index - 1].key}").performScrollTo().performClick()
                open(index)
            }
            val picture = hasContentDescription("图片 1") and inViewer
            compose.waitUntil(10_000) { compose.onAllNodes(picture, useUnmergedTree = true).fetchSemanticsNodes().size == 1 }
            compose.onNode(picture, useUnmergedTree = true).assertIsDisplayed()
        }
        assertEquals(ids, reads.toList())
    }
}
