package dev.codexpocket.app.data

import kotlinx.coroutines.*
import org.junit.Assert.*
import org.junit.Test

class PreviewReadTest {
    @Test fun leavingThePageDoesNotCancelAnAdmittedReadOrDeliverItsLateResult() = runBlocking {
        val repository = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        val admitted = CompletableDeferred<Unit>()
        val reply = CompletableDeferred<String>()
        val finished = CompletableDeferred<Unit>()
        var cancelled = false
        var shown: String? = null
        try {
            val page = launch {
                shown = awaitPreviewRead(repository) {
                    admitted.complete(Unit)
                    try { reply.await() }
                    catch (failure: CancellationException) { cancelled = true; throw failure }
                    finally { finished.complete(Unit) }
                }
            }
            withTimeout(5_000) { admitted.await() }
            page.cancelAndJoin()
            assertFalse(cancelled)
            assertFalse(finished.isCompleted)
            // A subsequent request can still finish while the old read drains.
            assertEquals("other", awaitPreviewRead(repository) { "other" })
            reply.complete("old review")
            withTimeout(5_000) { finished.await() }
            assertFalse(cancelled)
            assertNull(shown)
        } finally { repository.cancel() }
    }

    @Test fun aWaitingPageReceivesTheResultAndFailuresNormally() = runBlocking {
        val repository = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            assertEquals("review", awaitPreviewRead(repository) { "review" })
            val failure = runCatching { awaitPreviewRead(repository) { error("fixture failure") } }.exceptionOrNull()
            assertEquals("fixture failure", failure?.message)
        } finally { repository.cancel() }
    }
}
