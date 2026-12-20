package dev.codexpocket.app.data

import kotlinx.serialization.json.*

val pocketJson = Json { ignoreUnknownKeys = true; prettyPrint = false }
fun JsonObject.string(key: String, fallback: String = "") = (get(key) as? JsonPrimitive)?.contentOrNull ?: fallback
fun JsonObject.obj(key: String) = get(key) as? JsonObject ?: buildJsonObject {}
fun JsonObject.array(key: String) = get(key) as? JsonArray ?: JsonArray(emptyList())
fun JsonObject.flag(key: String, fallback: Boolean = false) = (get(key) as? JsonPrimitive)?.booleanOrNull ?: fallback
fun JsonObject.number(key: String, fallback: Long = 0) = (get(key) as? JsonPrimitive)?.longOrNull ?: fallback
fun JsonElement.asObject() = this as? JsonObject ?: buildJsonObject {}
fun jsonObject(vararg pairs: Pair<String, JsonElement>) = JsonObject(mapOf(*pairs))

data class ThreadKey(val computerId: String, val configStoreId: String, val nativeId: String) {
    val encoded: String get() = JsonArray(listOf(computerId, configStoreId, nativeId).map(::JsonPrimitive)).toString()
    companion object {
        /** What every encoded key of one computer starts with. */
        fun prefix(computerId: String) = JsonArray(listOf(JsonPrimitive(computerId))).toString().dropLast(1) + ","
        fun decode(value: String): ThreadKey {
            val a = pocketJson.parseToJsonElement(value).jsonArray
            require(a.size == 3)
            return ThreadKey(a[0].jsonPrimitive.content, a[1].jsonPrimitive.content, a[2].jsonPrimitive.content)
        }
    }
}

data class RuntimeInfo(val id: String, val source: String, val version: String, val configStoreId: String, val online: Boolean, val loadedThreadIds: Set<String>, val capabilities: Set<String>?,
    val capabilityFields: Map<String, Set<String>> = emptyMap(), val bridgeVersion: String? = null,
    val helperVersion: String? = null, val bridgeUpdatePending: Boolean = false, val role: String = "ordinary",
    val readinessStage: String? = null, val readinessTimedOut: Boolean = false,
    /** Whose runtime this is: [CodexAgent], or another agent the helper hosts, with the name the computer gives it. */
    val agent: String = CodexAgent, val agentName: String? = null) {
    val supportsServiceTier get() = "serviceTier" in capabilityFields["thread/settings/update"].orEmpty()
    /** Another agent's runtime that can be told which of its modes a conversation works in. */
    val supportsAgentMode get() = "agentMode" in capabilityFields["thread/settings/update"].orEmpty()
    companion object {
        fun from(o: JsonObject) = RuntimeInfo(o.string("id"), o.string("source"), o.string("version"), o.string("configStoreId"), o.flag("online"), o.array("loadedThreadIds").mapNotNull { (it as? JsonPrimitive)?.contentOrNull }.toSet(), (o["capabilities"] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }?.toSet(),
            o.obj("capabilityFields").mapValues { (_, value) -> (value as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }?.toSet().orEmpty() },
            o.string("bridgeVersion").takeIf(String::isNotBlank), o.string("helperVersion").takeIf(String::isNotBlank), o.flag("bridgeUpdatePending"), o.obj("role").string("kind", "ordinary"),
            o.obj("readiness").string("stage").takeIf(String::isNotBlank), o.obj("readiness").flag("timedOut"),
            o.string("agent").trim().ifEmpty { CodexAgent }, o.string("agentName").trim().takeIf(String::isNotEmpty))
    }
}

internal const val PersistentEffort = "persistent"

/** Match the provider's wire slug, never a display name or an arbitrary substring (6.30, 16.3). */
internal fun isGpt63(model: String): Boolean {
    val slug = model.substringAfterLast('/').lowercase()
    return slug == "gpt-6.3" || slug.startsWith("gpt-6.3-")
}

data class NativeModel(val id: String, val model: String, val name: String, val description: String, val efforts: List<String>, val defaultEffort: String, val images: Boolean, val isDefault: Boolean,
    val serviceTiers: Set<String> = emptySet(), val additionalSpeedTiers: Set<String> = emptySet()) {
    val supportsFast get() = "fast" in serviceTiers || "fast" in additionalSpeedTiers
    fun supportsEffort(value: String) = value in efforts && (value != PersistentEffort || isGpt63(model))
    companion object {
        private fun tiers(o: JsonObject, field: String) = o.array(field).mapNotNull { value ->
            (value as? JsonPrimitive)?.contentOrNull ?: (value as? JsonObject)?.let { it.string("id", it.string("serviceTier", it.string("speedTier"))) }
        }.filter(String::isNotBlank).toSet()
        fun from(o: JsonObject) = NativeModel(o.string("id"), o.string("model"), o.string("displayName"), o.string("description"), o.array("supportedReasoningEfforts").mapNotNull { it.asObject().string("reasoningEffort").takeIf(String::isNotBlank) }, o.string("defaultReasoningEffort"), o.array("inputModalities").any { it == JsonPrimitive("image") }, o.flag("isDefault"), tiers(o, "serviceTiers"), tiers(o, "additionalSpeedTiers"))
    }
}

data class NativeMode(val name: String, val mode: String, val model: String?, val effort: String?) {
    companion object {
        fun from(o: JsonObject): NativeMode? {
            val mode = o.string("mode").takeIf { it in setOf("plan", "default") } ?: return null
            return NativeMode(o.string("name", mode), mode, o.string("model").takeIf(String::isNotBlank), o.string("reasoning_effort").takeIf(String::isNotBlank))
        }
    }
    fun payload(model: String, effort: String?) = buildJsonObject {
        put("mode", mode)
        put("settings", buildJsonObject { put("model", model); put("reasoning_effort", effort?.let(::JsonPrimitive) ?: JsonNull); put("developer_instructions", JsonNull) })
    }
}

data class Cursor(val epoch: String, val sequence: Long) {
    fun compare(next: Cursor) = when {
        next.epoch != epoch -> CursorDecision.SNAPSHOT
        next.sequence <= sequence -> CursorDecision.DUPLICATE
        next.sequence == sequence + 1 -> CursorDecision.NEXT
        else -> CursorDecision.SNAPSHOT
    }
    fun json() = buildJsonObject { put("epoch", epoch); put("sequence", sequence) }
}
enum class CursorDecision { NEXT, DUPLICATE, SNAPSHOT }
fun Cursor.covers(event: Cursor) = epoch == event.epoch && event.sequence <= sequence

/** Native summary prose, including the older summary object shape. Never read reasoning content. */
private fun JsonElement.summaryText(): String? = when (this) {
    is JsonPrimitive -> takeIf { isString }?.content
    is JsonObject -> (get("text") as? JsonPrimitive)?.takeIf { it.isString && string("type") in setOf("", "summary_text") }?.content
    else -> null
}
private fun JsonObject.nativeSummaryParts(): List<String> = array("summary").mapNotNull { it.summaryText() }

data class TimelineItem(val turnId: String, val itemId: String, val type: String, val text: String = "", val status: String = "", val raw: JsonObject = buildJsonObject {}, val complete: Boolean = false,
    // Live lifecycle, or a native timed start at the tail of an active snapshot. Cache defaults to unknown.
    val liveStarted: Boolean = false,
    // Local row identity only. key below always retains its native (turnId,itemId) meaning.
    val presentationKey: String? = null) {
    val summaryParts: List<String> get() = when {
        "summary" in raw -> raw.nativeSummaryParts()
        // A native reasoning record without a summary contains no displayable thought text.
        "content" in raw -> emptyList()
        else -> text.split(Regex("\\r?\\n[ \\t]*\\r?\\n")).filter(String::isNotBlank)
    }
    val key get() = JsonArray(listOf(JsonPrimitive(turnId), JsonPrimitive(itemId))).toString()
    val displayKey get() = presentationKey ?: key
    val diff get() = if (type == "fileChange") raw.array("changes").joinToString("\n\n") { val c = it.asObject(); "--- ${c.string("path")}\n${c.string("diff")}" } else if (type == "turn/diff/updated") raw.obj("params").string("diff") else ""
    companion object {
        fun from(turn: String, item: JsonObject, complete: Boolean = true): TimelineItem {
            val type = item.string("type", "unknown")
            val text = when (type) {
                "agentMessage" -> item.string("text")
                "userMessage" -> item.array("content").mapNotNull { val c = it.asObject(); c.string("text").takeIf { c.string("type") == "text" } }.joinToString("\n")
                "commandExecution" -> listOf(item.string("command"), item.string("aggregatedOutput")).filter(String::isNotBlank).joinToString("\n\n")
                "reasoning" -> item.nativeSummaryParts().joinToString("\n\n")
                "plan" -> item.string("text")
                else -> item.string("text", item.string("output"))
            }
            return TimelineItem(turn, item.string("id"), type, text, item.string("status"), item, complete)
        }
    }
}

data class NativeTimeline(val items: Map<String, TimelineItem> = linkedMapOf(), val activeTurn: String? = null, val status: String = "", val completedTurns: Set<String> = emptySet(), val turns: Map<String, NativeTurnInfo> = emptyMap(),
    val activeFlags: Set<String> = emptySet(), val outgoingMessages: List<OutgoingUserMessage> = emptyList())

private fun JsonObject.nativeActiveFlags(): Set<String> = array("activeFlags").mapNotNull {
    (it as? JsonPrimitive)?.takeIf { value -> value.isString }?.content
}.toSet()

object NativeReducer {
    fun reduce(old: NativeTimeline, event: JsonObject, eventKey: String = "unknown"): NativeTimeline {
        val method = event.string("method")
        val p = event.obj("params")
        if (ConversationPresentation.hookType(method) || ConversationPresentation.hasHookMetadata(event)) return old
        val turn = p.string("turnId", p.obj("turn").string("id"))
        if (method == "turn/started") {
            if (turn.isBlank() || turn in old.completedTurns) return old
            val previous = old.turns[turn]
            if (previous?.status in setOf("completed", "failed", "interrupted")) return old
            val native = NativeTurnInfo.from(p.obj("turn"))
            val info = native.copy(id = turn, status = "inProgress", rootId = native.rootId ?: previous?.rootId,
                startedAtMs = native.startedAtMs ?: previous?.startedAtMs,
                // A running snapshot establishes only a partial observation, even if start is replayed.
                observedStartNanos = previous?.observedStartNanos ?: System.nanoTime().takeIf { previous == null || previous.status.isBlank() },
                observedParentId = previous?.observedParentId)
            return old.copy(activeTurn = turn, status = "inProgress", turns = old.turns + (turn to info))
        }
        if (method == "turn/completed") {
            if (turn.isBlank()) return old
            val previous = old.turns[turn]
            val native = NativeTurnInfo.from(p.obj("turn")).copy(status = p.obj("turn").string("status", "completed"))
            val info = native.copy(id = turn, rootId = native.rootId ?: previous?.rootId,
                startedAtMs = native.startedAtMs ?: previous?.startedAtMs,
                completedAtMs = native.completedAtMs ?: previous?.completedAtMs,
                durationMs = native.durationMs ?: previous?.durationMs,
                observedParentId = previous?.observedParentId,
                observedDurationMs = previous?.observedStartNanos?.let { (System.nanoTime() - it).takeIf { nanos -> nanos >= 0 }?.div(1_000_000) }
                    ?: previous?.observedDurationMs?.takeIf { previous.status == native.status })
            val result = old.copy(activeTurn = if (old.activeTurn == turn) null else old.activeTurn, status = info.status, completedTurns = old.completedTurns + turn, turns = old.turns + (turn to info),
                items = old.items.mapValues { (_, item) ->
                    if (item.turnId == turn && item.type == "contextCompaction") item.copy(liveStarted = false) else item
                })
            val message = p.obj("turn").obj("error").string("message")
            if (message.isBlank() && result.status != "failed") return result
            val failure = TimelineItem(turn, "turn-error:$turn", "error", message, "failed",
                raw = buildJsonObject { put("error", p.obj("turn").obj("error")); put("willRetry", false) }, complete = true)
            return result.copy(items = LinkedHashMap(result.items).apply { put(failure.key, failure) })
        }
        if (method == "thread/status/changed") {
            val status = p.obj("status").string("type")
            return old.copy(status = status, activeFlags = p.obj("status").nativeActiveFlags(),
                items = if (status in setOf("idle", "notLoaded", "systemError")) old.items.mapValues { (_, item) ->
                    if (item.type == "contextCompaction") item.copy(liveStarted = false) else item
                } else old.items)
        }
        // Deprecated but still present in the native schema: ContextCompactedNotification.
        if (method == "thread/compacted") {
            if (turn.isBlank()) return old
            val items = LinkedHashMap(old.items)
            val existing = items.values.lastOrNull { it.turnId == turn && it.type == "contextCompaction" }
            val completed = existing?.copy(complete = true, liveStarted = false) ?: TimelineItem.from(turn,
                buildJsonObject { put("id", "compacted:$turn"); put("type", "contextCompaction") }, complete = true)
            items[completed.key] = completed
            return old.copy(items = items)
        }
        val next: TimelineItem = when (method) {
            "item/started", "item/completed" -> {
                val native = TimelineItem.from(turn, p.obj("item"), method == "item/completed").copy(liveStarted = method == "item/started")
                if (method == "item/started" && native.type == "reasoning" &&
                    (turn in old.completedTurns || old.turns[turn]?.status in setOf("completed", "failed", "interrupted"))) return old
                // Replayed starts must not revive compaction in a terminal native turn.
                if (method == "item/started" && native.type == "contextCompaction" &&
                    (turn in old.completedTurns || old.turns[turn]?.status in setOf("completed", "failed", "interrupted"))) return old
                val existing = old.items[native.key]
                if (method == "item/completed" && native.type == "reasoning" && existing != null && "summary" !in native.raw && existing.summaryParts.isNotEmpty()) {
                    // Some completion envelopes carry only identity/content. Preserve already
                    // received summary prose; an explicit summary (including []) still replaces it.
                    val parts = existing.summaryParts
                    native.copy(text = parts.filter(String::isNotBlank).joinToString("\n\n"),
                        raw = JsonObject(native.raw + ("summary" to JsonArray(parts.map(::JsonPrimitive)))))
                } else if (method == "item/completed" || existing == null) native
                else {
                    if (existing.complete) return old
                    // Starts add lifecycle metadata; only completion/snapshots replace accumulated text.
                    val raw = JsonObject(existing.raw + native.raw + if (existing.type == "reasoning" && "summary" in existing.raw)
                        mapOf("summary" to existing.raw.getValue("summary")) else emptyMap())
                    native.copy(text = existing.text.ifBlank { native.text }, raw = raw)
                }
            }
            "item/reasoning/summaryPartAdded", "item/reasoning/summaryTextDelta" -> {
                if (turn in old.completedTurns || old.turns[turn]?.status in setOf("completed", "failed", "interrupted")) return old
                val seed = TimelineItem(turn, p.string("itemId"), "reasoning")
                val existing = old.items[seed.key] ?: seed
                if (existing.complete) return old
                val index = (p["summaryIndex"] as? JsonPrimitive)?.intOrNull ?: return old
                if (index !in 0..4095) return old
                val parts = existing.raw.array("summary").map { it.summaryText().orEmpty() }.toMutableList()
                if ("summary" !in existing.raw) parts += existing.summaryParts
                while (parts.size <= index) parts += ""
                if (method.endsWith("summaryTextDelta")) parts[index] += p.string("delta")
                existing.copy(text = parts.filter(String::isNotBlank).joinToString("\n\n"), raw = JsonObject(existing.raw + ("summary" to JsonArray(parts.map(::JsonPrimitive)))), liveStarted = true)
            }
            "item/agentMessage/delta", "item/commandExecution/outputDelta", "item/plan/delta" -> {
                val type = when (method) {
                    "item/agentMessage/delta" -> "agentMessage"
                    "item/commandExecution/outputDelta" -> "commandExecution"
                    "item/plan/delta" -> "plan"
                    else -> "reasoning"
                }
                val seed = TimelineItem(turn, p.string("itemId"), type)
                val existing = old.items[seed.key] ?: seed
                if (existing.complete) return old
                existing.copy(text = existing.text + p.string("delta"), liveStarted = true)
            }
            else -> {
                if (!ConversationPresentation.eventVisible(method)) return old
                TimelineItem(turn, p.string("itemId", "event:$eventKey"), method, p.string("message", p.obj("error").string("message")), raw = event, complete = true)
            }
        }
        if (next.itemId.isBlank() || !ConversationPresentation.visible(next)) return old
        return old.copy(items = LinkedHashMap(old.items).apply {
            if (next.type !in setOf("userMessage", "contextCompaction")) entries.forEach { entry ->
                val item = entry.value
                if (item.turnId == next.turnId && item.type == "contextCompaction" && item.liveStarted) {
                    // Native retries are still the same operation; a later tool/message is not.
                    val error = next.type in setOf("error", "turn/error", "thread/error", "turn/failed")
                    val retry = (p["willRetry"] as? JsonPrimitive)?.booleanOrNull
                    if (!error || retry != true) entry.setValue(item.copy(liveStarted = false,
                        status = if (error && retry == false) "failed" else item.status))
                }
            }
            put(next.key, next)
        })
    }

    fun snapshot(thread: JsonObject): NativeTimeline {
        val items = linkedMapOf<String, TimelineItem>()
        var active: String? = null
        val completed = mutableSetOf<String>()
        val metadata = linkedMapOf<String, NativeTurnInfo>()
        for (turnValue in thread.array("turns")) {
            val turn = turnValue.asObject()
            metadata[turn.string("id")] = NativeTurnInfo.from(turn)
            if (turn.string("status") == "inProgress") active = turn.string("id")
            else if (turn.string("status") in setOf("completed", "interrupted", "failed")) completed += turn.string("id")
            for (item in turn.array("items")) {
                val nativeItem = item.asObject()
                val itemCompleted = (nativeItem["completedAtMs"] as? JsonPrimitive)?.longOrNull?.takeIf { it >= 0 } != null
                // Native legacy ContextCompactedEvent history is an already
                // completed marker with no timing fields. A timed start remains
                // unfinished until item completion; turn outcome is independent.
                val legacyCompacted = nativeItem.string("type") == "contextCompaction" &&
                    nativeItem["startedAtMs"].let { it == null || it == JsonNull } &&
                    nativeItem["completedAtMs"].let { it == null || it == JsonNull } &&
                    nativeItem.string("status").isBlank()
                val type = nativeItem.string("type")
                // An exec that yielded can still be producing output after the turn ends.
                val runningProcess = ConversationTerminals.runningProcess(type, nativeItem)
                val complete = itemCompleted || legacyCompacted ||
                    (type == "reasoning" && nativeItem.string("status") in setOf("completed", "failed", "interrupted")) ||
                    (type != "contextCompaction" && !runningProcess && turn.string("status") != "inProgress")
                val value = TimelineItem.from(turn.string("id"), nativeItem, complete)
                if (ConversationPresentation.visible(value)) items[value.key] = value
            }
            if (turn.string("status") == "failed" || turn.obj("error").string("message").isNotBlank()) {
                val failure = TimelineItem(turn.string("id"), "turn-error:${turn.string("id")}", "error", turn.obj("error").string("message"), "failed",
                    raw = buildJsonObject { put("error", turn.obj("error")); put("willRetry", false) }, complete = true)
                items[failure.key] = failure
            }
        }
        // Recover mid-compaction only from a recorded native start on the active turn's tail.
        // Untimed historical markers, terminal turns, later actions and Room cache are not running evidence.
        if (thread.obj("status").string("type") in setOf("", "active")) {
            // Inspect the native tail before display filtering: even an unknown later action invalidates it.
            val nativeTurn = thread.array("turns").lastOrNull { it.asObject().string("id") == active }?.asObject()
            val tail = nativeTurn?.array("items")?.lastOrNull { it.asObject().string("type") != "userMessage" }?.asObject()
            val item = items.values.lastOrNull { it.turnId == active && it.itemId == tail?.string("id") }
            val startedAt = (tail?.get("startedAtMs") as? JsonPrimitive)?.longOrNull
            if (tail?.string("type") == "contextCompaction" && item != null && !item.complete && startedAt != null && startedAt >= 0)
                items[item.key] = item.copy(liveStarted = true)
        }
        return NativeTimeline(items, active, thread.obj("status").string("type"), completed, metadata, thread.obj("status").nativeActiveFlags())
    }
}

data class PendingApproval(val runtimeId: String, val requestId: JsonElement, val method: String, val params: JsonObject, val submitted: Boolean = false) {
    val key get() = JsonArray(listOf(JsonPrimitive(runtimeId), requestId)).toString()
    val threadId get() = params.string("threadId")
    fun matches(runtime: String, id: JsonElement) = runtimeId == runtime && requestId == id
}

object CommandPolicy {
    fun canAutomaticallyReplay(@Suppress("UNUSED_PARAMETER") status: String) = false
    fun blocksNewSend(status: String) = status in setOf("submitted", "unknown", "not_found")
    /** Writes that only connect a conversation; sending is gated by their access/recovery state. */
    val connectionMethods = setOf("threads/takeover", "thread/access/update")
}
