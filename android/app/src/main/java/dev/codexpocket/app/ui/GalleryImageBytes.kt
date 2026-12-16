package dev.codexpocket.app.ui

import android.util.LruCache
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit

/** Keep verified encoded bytes across thumbnail/viewer decoding and cell recycling. */
internal class GalleryImageBytes(
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
    byteLimit: Int = 24 * 1024 * 1024,
) {
    private val cache = object : LruCache<String, ByteArray>(byteLimit) {
        override fun sizeOf(key: String, value: ByteArray) = value.size
    }
    private val pending = mutableMapOf<String, Deferred<ByteArray>>()
    private val downloads = Semaphore(4)
    private val gate = Any()
    fun cached(key: String): ByteArray? = cache.get(key)

    suspend fun get(key: String, read: suspend () -> ByteArray): ByteArray {
        val job = synchronized(gate) {
            cache.get(key)?.let { return it }
            pending[key] ?: scope.async(start = CoroutineStart.LAZY) {
                downloads.withPermit { read().also { bytes -> synchronized(gate) { cache.put(key, bytes) } } }
            }.also { pending[key] = it }
        }
        // Publish first: even an immediate failure must be removed so manual retry works.
        job.invokeOnCompletion { synchronized(gate) { if (pending[key] === job) pending.remove(key) } }
        job.start()
        return job.await()
    }
}
