package dev.codexpocket.app.ui

import kotlinx.coroutines.*
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class GalleryImageBytesTest {
    @Test fun thumbnailAndViewerShareOneReadEvenWhenThumbnailLeavesComposition() = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val cache = GalleryImageBytes(scope, 16)
            val started = CompletableDeferred<Unit>()
            val finish = CompletableDeferred<Unit>()
            var calls = 0
            val thumbnail = async { cache.get("owner:image") { calls++; started.complete(Unit); finish.await(); byteArrayOf(1, 2) } }
            started.await()
            thumbnail.cancelAndJoin()
            val viewer = async { cache.get("owner:image") { error("Downloaded twice") } }
            finish.complete(Unit)
            assertArrayEquals(byteArrayOf(1, 2), viewer.await())
            assertArrayEquals(byteArrayOf(1, 2), cache.get("owner:image") { error("Cache missed") })
            assertEquals(1, calls)
        } finally { scope.cancel() }
    }

    @Test fun failureIsRetryableAndOwnersNeverShareBytes() = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val cache = GalleryImageBytes(scope, 16)
            try { cache.get("a:image") { error("fixture") }; fail("failure swallowed") }
            catch (_: IllegalStateException) { }
            assertArrayEquals(byteArrayOf(1), cache.get("a:image") { byteArrayOf(1) })
            assertArrayEquals(byteArrayOf(2), cache.get("b:image") { byteArrayOf(2) })
        } finally { scope.cancel() }
    }

    @Test fun encodedCacheEvictsByBytesAndDoesNotSerializeUnrelatedImages() = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val cache = GalleryImageBytes(scope, 3)
            val started = CompletableDeferred<Unit>()
            val finish = CompletableDeferred<Unit>()
            val slow = async { cache.get("slow") { started.complete(Unit); finish.await(); byteArrayOf(1, 2) } }
            started.await()
            val fast: ByteArray = withTimeout(2_000) { cache.get("fast") { byteArrayOf(3, 4) } }
            assertArrayEquals(byteArrayOf(3, 4), fast)
            finish.complete(Unit)
            slow.await()
            var reloaded = false
            cache.get("fast") { reloaded = true; byteArrayOf(3, 4) }
            assertTrue(reloaded)
        } finally { scope.cancel() }
    }
}
