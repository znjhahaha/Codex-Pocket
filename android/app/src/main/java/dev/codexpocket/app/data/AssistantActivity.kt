package dev.codexpocket.app.data

import kotlinx.serialization.json.*

/** Public tool progress, supplied by the runtime. Tool arguments and output are never read here. */
data class AssistantActivity(val id: String, val kind: String, val label: String, val status: String,
    val startedAtMs: Long? = null, val completedAtMs: Long? = null, val detail: String? = null) {
    val terminal get() = status in setOf("completed", "failed", "interrupted")

    companion object {
        const val MAX_ITEMS = 64
        private val kinds = setOf("command", "file_change", "web_search", "tool", "browser", "subagent")
        private val statuses = setOf("running", "completed", "failed", "interrupted", "unknown")

        /** The same bounded contract is used by snapshots and notifications. */
        fun listFrom(raw: JsonElement?): List<AssistantActivity>? {
            val array = raw as? JsonArray ?: return null
            if (array.size > MAX_ITEMS) return null
            val ids = mutableSetOf<String>()
            return array.map { value ->
                val o = value as? JsonObject ?: return null
                fun text(key: String) = (o[key] as? JsonPrimitive)?.takeIf { it.isString }?.content
                val id = text("id")?.takeIf { it.isNotBlank() && it.length <= 256 && '\u0000' !in it } ?: return null
                val kind = text("kind")?.takeIf { it in kinds } ?: return null
                val status = text("status")?.takeIf { it in statuses } ?: return null
                val label = text("label")?.takeIf { it.isNotBlank() && '\u0000' !in it } ?: return null
                if (!ids.add(id)) return null
                val times = listOf("startedAtMs", "completedAtMs").map { key ->
                    val v = o[key]?.takeUnless { it is JsonNull }
                    if (v == null) null else (v as? JsonPrimitive)?.takeUnless { it.isString }?.longOrNull?.takeIf { it >= 0 } ?: return null
                }
                val detail = if (o["detail"] == null || o["detail"] is JsonNull) null else text("detail") ?: return null
                AssistantActivity(id, kind, label.activityText(1024), status, times[0], times[1], detail?.activityText(2048))
            }
        }
    }
}

private fun String.activityText(limit: Int) = take(limit).let { if (it.lastOrNull()?.isHighSurrogate() == true) it.dropLast(1) else it }

/** A full, replaceable activity window. Identity and read revision keep it with its own operation. */
data class AssistantLiveActivity(val runtimeId: String, val conversationId: String?, val threadId: String?,
    val activity: List<AssistantActivity>, val revision: Long, val verified: Boolean = true)

data class AssistantActivityCursor(val epoch: String, val sequence: Long, val retiredEpochs: Set<String> = emptySet())

/** New terminal metadata can fill in native times and errors; a failed tool never becomes successful. */
internal fun List<AssistantActivity>.preservingActivityResults(previous: List<AssistantActivity>): List<AssistantActivity> {
    val known = previous.associateBy { it.id }
    return map { next ->
        val before = known[next.id]
        when {
            before?.terminal != true -> next
            !next.terminal || (before.status == "failed" && next.status != "failed") ||
                (before.status == "interrupted" && next.status == "completed") -> before
            else -> next.copy(startedAtMs = next.startedAtMs ?: before.startedAtMs,
                completedAtMs = next.completedAtMs ?: before.completedAtMs,
                detail = next.detail?.takeIf { it.isNotBlank() } ?: before.detail)
        }
    }.takeLast(AssistantActivity.MAX_ITEMS)
}

internal fun AssistantLiveActivity.belongsTo(snapshot: AssistantSnapshot, operation: AssistantOperation? = null): Boolean =
    runtimeId == snapshot.runtimeId && conversationId == snapshot.conversationId &&
        (operation == null || ((operation.conversationId == null || operation.conversationId == conversationId) &&
            (operation.threadId == null || threadId == null || operation.threadId == threadId)))

/** Snapshot writes and live projection share this merge, including late/cached reads. */
internal fun AssistantUiState.reconcileActivity(previous: AssistantSnapshot?, mark: Long?): AssistantUiState {
    val current = snapshot ?: return this
    val old = previous?.takeIf { it.runtimeId == current.runtimeId && it.conversationId == current.conversationId }
    val held = liveCoordinatorActivity.filter { (id, live) -> live.belongsTo(current, current.operations.firstOrNull { it.id == id }) }
    val operations = current.operations.map { op ->
        val before = old?.operations?.firstOrNull { it.id == op.id && it.conversationId == op.conversationId && it.threadId == op.threadId }?.activity
        val live = held[op.id]
        val latest = when {
            mark != null && mark < 0 && before != null && live == null -> before
            live != null && (mark == null || mark < live.revision || op.activity == null) -> live.activity.preservingActivityResults(op.activity.orEmpty())
            op.activity != null -> op.activity.preservingActivityResults(live?.activity.orEmpty())
            else -> before
        }?.preservingActivityResults(before.orEmpty())
        op.copy(activity = latest)
    }
    val unsettled = held.filter { (id, live) -> mark == null || mark < live.revision ||
        current.operations.firstOrNull { it.id == id }?.activity == null }
    return copy(snapshot = current.copy(operations = operations), liveCoordinatorActivity = unsettled)
}

/** Only real activity enters the conversation. A frame can arrive just before its operation's first snapshot. */
fun AssistantUiState.activityOperations(): List<Pair<AssistantOperation, Boolean>> {
    val current = snapshot ?: return emptyList()
    val held = liveCoordinatorActivity.filter { (id, live) -> live.belongsTo(current, current.operations.firstOrNull { it.id == id }) }
    val operations = current.operations + held.filterKeys { id -> current.operations.none { it.id == id } }.map { (id, live) ->
        AssistantOperation(id, "Coordinator", null, AssistantOperationPhase.Running, false, live.threadId, null, null,
            conversationId = live.conversationId)
    }
    return operations.distinctBy { it.id }.mapNotNull { op ->
        val live = held[op.id]
        val saved = op.activity.orEmpty()
        val window = if (live == null) saved else if (op.phase in setOf(AssistantOperationPhase.Completed,AssistantOperationPhase.Failed,AssistantOperationPhase.Paused)) {
            // A trailing frame may enrich a final snapshot, but cannot remove a tool the snapshot already retained.
            val latest = live.activity.associateBy { it.id }
            (saved + live.activity).distinctBy { it.id }.map { latest[it.id] ?: it }
        } else live.activity
        val items = window.preservingActivityResults(saved)
        if (items.isEmpty()) null else op.copy(activity = items) to (live?.verified ?: (current.fresh != false && current.runtimeReady != false))
    }
}
