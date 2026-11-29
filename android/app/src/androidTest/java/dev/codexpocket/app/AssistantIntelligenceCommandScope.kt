package dev.codexpocket.app

import android.os.SystemClock
import dev.codexpocket.app.data.*
import dev.codexpocket.wire.PocketConnection
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.*

/** Test-only provenance. Parsed UI operations deliberately omit the retained handoff prompt. */
internal data class IntelligenceOperationSource(val id: String, val messages: Set<String>, val managedOperations: Set<String>) {
    companion object {
        fun from(row: JsonObject): IntelligenceOperationSource {
            val messages = checkNotNull(row["user_message_ids"] as? JsonArray) { "Coordinator source message IDs are missing" }
            val prompt = row.string("prompt")
            val managed = if ("\nManaged events: " in prompt)
                pocketJson.parseToJsonElement(prompt.substringAfter("\nManaged events: ").substringBefore("\nActive jobs: ")).jsonObject.keys
            else emptySet()
            return IntelligenceOperationSource(row.string("id"), messages.map { it.jsonPrimitive.content }.toSet(), managed)
        }
    }
}

internal data class IntelligenceRecoveryLink(val originalId: String, val successorId: String, val queuedEventId: String, val queuedSequence: Long, val successorSequence: Long)

internal data class IntelligenceCommandScope(val directIds: Set<String>, val operations: List<AssistantOperation>, val completeMetadata: Boolean,
    val recoveryLinks: List<IntelligenceRecoveryLink> = emptyList()) {
    val effectiveOperations get() = operations.filter { op -> recoveryLinks.none { it.originalId == op.id } }
    fun requireNoFailure() = check(effectiveOperations.none { it.phase == AssistantOperationPhase.Failed || it.handoffRecovery != null }) {
        "This command's coordinator failed or requires handoff recovery; no automatic retry: " +
            effectiveOperations.filter { it.phase == AssistantOperationPhase.Failed || it.handoffRecovery != null }.joinToString { it.id }
    }
    val completed get() = completeMetadata && directIds.isNotEmpty() && directIds.all { id -> operations.any { it.id == id } } &&
        effectiveOperations.any { it.id in directIds } && effectiveOperations.all { it.phase == AssistantOperationPhase.Completed }
}

internal fun intelligenceCommandScope(command: String, operations: List<AssistantOperation>, sources: Collection<IntelligenceOperationSource>,
    executionIds: Set<String>, events: List<AssistantEvent> = emptyList()): IntelligenceCommandScope {
    val direct = sources.filter { "user:$command" in it.messages }.map { it.id }.toSet()
    val related = sources.filter { it.id in direct || it.managedOperations.any(executionIds::contains) }.map { it.id }.toSet()
    val coordinators = operations.filter { it.role == "Coordinator" }
    val sourceById = sources.associateBy { it.id }
    val firstEvents = events.filter { it.operationId != null }.groupBy { it.operationId }.mapValues { (_, rows) -> rows.minOf { it.sequence } }
    val recoveryLinks = coordinators.filter { it.id in direct }.mapNotNull { original ->
        // The service emits recovery_queued only after proving this original handoff was
        // never dispatched. A newer same-command operation alone is not recovery evidence.
        if (original.phase != AssistantOperationPhase.Paused || original.threadId != null || original.suspended ||
            original.question != null || original.heldInputs.isNotEmpty()) return@mapNotNull null
        val queued = events.singleOrNull { it.operationId == original.id && it.kind == "recovery_queued" } ?: return@mapNotNull null
        val successors = coordinators.filter { next -> next.id in direct && next.id != original.id &&
            next.conversationId == original.conversationId && sourceById[next.id]?.messages == sourceById[original.id]?.messages &&
            firstEvents[next.id]?.let { it > queued.sequence } == true }
        val first = successors.minOfOrNull { firstEvents.getValue(it.id) } ?: return@mapNotNull null
        val next = successors.singleOrNull { firstEvents[it.id] == first } ?: return@mapNotNull null
        IntelligenceRecoveryLink(original.id, next.id, queued.id, queued.sequence, first)
    }
    return IntelligenceCommandScope(direct, coordinators.filter { it.id in related },
        coordinators.all { op -> sources.any { it.id == op.id } }, recoveryLinks)
}

/** Read immutable provenance once per new coordinator, using the existing authenticated app channel. */
internal class IntelligenceCommandSources {
    private val sources = linkedMapOf<String, IntelligenceOperationSource>()
    private var readAt: Long? = null

    fun read(test: AssistantIntelligenceLiveDeviceTest, command: String, entry: Map<String, JsonElement>): IntelligenceCommandScope {
        val current = test.snapshot
        val ids = current.operations.filter { it.role == "Coordinator" }.map { it.id }.toSet()
        if (!sources.keys.containsAll(ids) && (readAt == null || SystemClock.elapsedRealtime() - checkNotNull(readAt) >= 2_000)) {
            readAt = SystemClock.elapsedRealtime()
            val repository = test.repository
            val computer = repository.state.value.computerId
            check(test.outbox.all().single { it.commandId == command }.binding.computerId == computer)
            val field = PocketRepository::class.java.getDeclaredField("client").apply { isAccessible = true }
            val transport = checkNotNull(field.get(repository) as? PocketConnection) { "No authenticated PocketConnection" }
            val raw = runBlocking { withTimeout(10_000) {
                transport.request("assistant/read", buildJsonObject { put("conversationId", test.conversation) }, timeoutMillis = 8_000).jsonObject
            } }
            check(field.get(repository) === transport && repository.state.value.computerId == computer && raw.string("conversationId") == test.conversation) {
                "Command provenance read changed connection or conversation"
            }
            raw.array("operations").map { it.jsonObject }.filter { it.string("role") == "Coordinator" }.forEach {
                val source = IntelligenceOperationSource.from(it)
                sources[source.id] = source
            }
        }
        // Use this stage's saved job head, never today's head of an independently continued job.
        val job = entry["job"] as? JsonObject
        val taskId = job?.string("activeTaskId")?.takeIf(String::isNotBlank) ?: job?.string("jobId")
        val prior = (entry["priorOperations"] as? JsonArray).orEmpty().map { it.jsonPrimitive.content }.toSet()
        val executions = current.operations.filter { it.role == "Execution" && taskId != null && it.taskId == taskId && it.id !in prior }.map { it.id }.toSet()
        val scope = intelligenceCommandScope(command, current.operations, sources.values, executions, current.events)
        test.record["commandScope:$command"] = buildJsonObject {
            put("directOperationIds", JsonArray(scope.directIds.map(::JsonPrimitive)))
            put("relatedOperationIds", JsonArray(scope.operations.map { JsonPrimitive(it.id) }))
            put("executionOperationIds", JsonArray(executions.map(::JsonPrimitive)))
            put("completeMetadata", scope.completeMetadata)
            put("effectiveOperationIds", JsonArray(scope.effectiveOperations.map { JsonPrimitive(it.id) }))
            put("recoveryLinks", JsonArray(scope.recoveryLinks.map { link -> buildJsonObject {
                put("originalOperationId", link.originalId); put("successorOperationId", link.successorId)
                put("queuedEventId", link.queuedEventId); put("queuedSequence", link.queuedSequence); put("successorFirstSequence", link.successorSequence)
            } }))
        }
        return scope
    }
}
