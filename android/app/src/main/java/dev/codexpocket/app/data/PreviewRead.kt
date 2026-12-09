package dev.codexpocket.app.data

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async

/**
 * The page can stop waiting or disappear while a read is in flight. Let that read finish in the repository's
 * lifetime: cancelling an admitted P2P request closes its whole connection, including unrelated conversations.
 */
internal suspend fun <T> awaitPreviewRead(scope: CoroutineScope, read: suspend () -> T): T =
    scope.async { read() }.await()
