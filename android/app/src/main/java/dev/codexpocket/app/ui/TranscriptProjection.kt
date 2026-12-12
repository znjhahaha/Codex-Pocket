package dev.codexpocket.app.ui

import androidx.compose.runtime.*
import dev.codexpocket.app.data.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.withContext

private class TranscriptProjectionInput(val scope: String, val timeline: NativeTimeline, val expansions: Set<String>,
    val blockedTurns: Set<String>, val resolvedRequestIds: Set<String>, val agentLiveStatuses: Map<String, AgentLiveStatus>) {
    /** The timeline by identity: comparing two long conversations item by item on every recomposition is work for nothing. */
    fun same(other: TranscriptProjectionInput) = scope == other.scope && timeline === other.timeline && expansions == other.expansions &&
        blockedTurns == other.blockedTurns && resolvedRequestIds == other.resolvedRequestIds && agentLiveStatuses == other.agentLiveStatuses
}

internal class TranscriptProjectionMemory {
    var rows by mutableStateOf(emptyList<TranscriptRow>())
    internal var scope: String? by mutableStateOf(null)
}
/** Snapshot grouping and process expansion never run on the scrolling/IME thread. */
@Composable
internal fun rememberTranscriptRows(scope: String, timeline: NativeTimeline, expansions: Set<String>,
    blockedTurns: Set<String> = emptySet(), retained: TranscriptProjectionMemory? = null,
    resolvedRequestIds: Set<String> = emptySet(), agentLiveStatuses: Map<String, AgentLiveStatus> = emptyMap()): List<TranscriptRow> {
    val memory = retained ?: remember(scope) { TranscriptProjectionMemory() }
    val input = TranscriptProjectionInput(scope, timeline, expansions, blockedTurns, resolvedRequestIds, agentLiveStatuses)
    val latest = remember(memory) { mutableStateOf(input, referentialEqualityPolicy()) }
    if (!latest.value.same(input)) latest.value = input
    val wanted by latest
    LaunchedEffect(memory) {
        // One projection at a time, always of the newest timeline. A reply being written changes the timeline many
        // times a second: restarting the projection for each change threw away every one that took longer than the
        // gap between two changes, and the rows stood still until the writing paused. What is in hand is finished
        // and shown, and whatever arrived meanwhile is projected next.
        snapshotFlow { wanted }.conflate().collect { now ->
            val previous = if (memory.scope == now.scope) memory.rows.associateBy { it.key } else emptyMap()
            val next = withContext(Dispatchers.Default) {
                expandTaskRows(ConversationPresentation.rows(now.timeline, now.blockedTurns, resolvedRequestIds = now.resolvedRequestIds,
                    agentLiveStatuses = now.agentLiveStatuses), now.expansions)
                    .map { row -> previous[row.key]?.takeIf { it == row } ?: row }
            }
            memory.rows = next
            memory.scope = now.scope
        }
    }
    return memory.rows.takeIf { memory.scope == scope }.orEmpty()
}
