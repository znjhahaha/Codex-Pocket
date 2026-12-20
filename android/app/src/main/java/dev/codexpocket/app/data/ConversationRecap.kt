package dev.codexpocket.app.data

import kotlinx.serialization.json.*

/**
 * The last thing a reader had on record in a conversation. [place] counts the items of [turn] that were there, the
 * marked one included: a conversation read again from Codex's history may name its items differently, and then the
 * turn and the place still say where the reader was. [complete] is false for an item that was still being written.
 */
data class RecapMark(val item: String, val turn: String, val place: Int, val complete: Boolean) {
    fun json() = buildJsonObject { put("item", item); put("turn", turn); put("place", place); put("complete", complete) }
    companion object {
        fun read(o: JsonObject) = RecapMark(o.string("item"), o.string("turn"), o.number("place").toInt(), o.flag("complete", true))
    }
}

/**
 * An absence the reader is told about: what was on record when they left ([from], at [left]), when they came back,
 * and, once the conversation has been read again, the last item that belongs to it ([until]). What arrives after
 * that happened in front of the reader and is not part of it.
 */
data class RecapSpan(val from: RecapMark, val left: Long, val back: Long, val until: String? = null) {
    fun json() = buildJsonObject { put("from", from.json()); put("left", left); put("back", back); until?.let { put("until", it) } }
    companion object {
        fun read(o: JsonObject) = RecapSpan(RecapMark.read(o.obj("from")), o.number("left"), o.number("back"), o.string("until").takeIf(String::isNotEmpty))
    }
}

/** What is kept for one conversation: when it was last in front of the reader, what was on record then, and an absence not yet read or put away. */
data class RecapRecord(val at: Long, val seen: RecapMark? = null, val span: RecapSpan? = null) {
    fun json() = buildJsonObject { put("at", at); seen?.let { put("seen", it.json()) }; span?.let { put("span", it.json()) } }
    companion object {
        fun read(text: String): RecapRecord? = runCatching {
            val o = pocketJson.parseToJsonElement(text).jsonObject
            RecapRecord(o.number("at"), (o["seen"] as? JsonObject)?.let(RecapMark::read)?.takeIf { it.item.isNotEmpty() },
                (o["span"] as? JsonObject)?.let(RecapSpan::read)?.takeIf { it.from.item.isNotEmpty() })
        }.getOrNull()
    }
}

enum class RecapTurn { Finished, Failed, Interrupted, Running }

/**
 * What happened in a conversation while its reader was away, counted from its items. [files] are the paths changed,
 * each once, in the order they were first changed; [commands] ran to an end and [failed] of them with a code other
 * than 0; [turns] finished well, and [last] is how the latest one stands. [items] are the new rows of any kind, and
 * [unseen] their keys in order, the first being where the reader takes up again.
 */
data class RecapSummary(val awayMillis: Long, val files: List<String>, val commands: Int, val failed: Int, val turns: Int,
    val last: RecapTurn?, val items: Int, val unseen: List<String>)

object ConversationRecaps {
    /** An absence shorter than this is not told about: the reader has hardly been away. */
    const val AWAY_MILLIS = 180_000L

    /** The last item on record now. One the phone only put there for a message on its way out is not on record yet. */
    fun mark(timeline: NativeTimeline): RecapMark? {
        val items = timeline.items.values
        val last = items.lastOrNull { !it.raw.flag("_pocketOptimistic") } ?: return null
        var place = 0
        for (item in items) { if (item.turnId == last.turnId) place++; if (item === last) break }
        return RecapMark(last.key, last.turnId, place, last.complete)
    }

    /**
     * The absence to tell about as a conversation comes in front of its reader at [now]. Nothing for one never looked
     * at, nor for one left less than [AWAY_MILLIS] ago. One told about before and neither read nor put away is still
     * to be told about, and reaches to now when the reader has been away again.
     */
    fun arrive(record: RecapRecord?, now: Long): RecapSpan? {
        record ?: return null
        val away = now - record.at >= AWAY_MILLIS
        record.span?.let { return if (away) it.copy(back = now, until = null) else it }
        val seen = record.seen ?: return null
        return if (away) RecapSpan(seen, record.at, now) else null
    }

    /** Where in [items] the part the reader has not seen begins; null where that cannot be said. */
    private fun start(items: List<TimelineItem>, timeline: NativeTimeline, span: RecapSpan): Int? {
        val from = span.from
        val at = items.indexOfFirst { it.key == from.item }
        // An item left half written has more to it now: it is read again.
        if (at >= 0) return if (from.complete) at + 1 else at
        val turn = items.indices.filter { items[it].turnId == from.turn }
        if (turn.isNotEmpty()) return turn.getOrNull(if (from.complete) from.place else from.place - 1) ?: (turn.last() + 1)
        // The turn is not among those read any more. What is read is new only if all of it began after the reader left.
        val began = items.firstOrNull()?.let { timeline.turns[it.turnId]?.startedAtMs } ?: return null
        return if (began >= span.left) 0 else null
    }

    private fun exit(item: TimelineItem) = (item.raw["exitCode"] as? JsonPrimitive)?.intOrNull
    private fun changes(item: TimelineItem) = item.type == "fileChange" && item.complete &&
        item.status !in setOf("failed", "declined", "interrupted", "inProgress")

    /** What [span] holds, or null when nothing in it has come to an end: there is then nothing to tell. */
    fun summary(timeline: NativeTimeline, span: RecapSpan): RecapSummary? {
        val items = timeline.items.values.toList()
        val start = start(items, timeline, span) ?: return null
        val end = span.until?.let { key -> items.indexOfLast { it.key == key }.takeIf { it >= 0 } } ?: items.lastIndex
        if (start > end) return null
        val unseen = items.subList(start, end + 1).filter { ConversationPresentation.visible(it) && !ConversationPresentation.silent(it) && it.type != "reasoning" }
        if (unseen.none { it.complete }) return null
        val files = LinkedHashSet<String>()
        unseen.groupBy { it.turnId }.forEach { (turn, own) ->
            val recorded = own.filter(::changes)
            // A turn that lies wholly in the absence and kept no record of its edits still has its diff.
            val changed = recorded.ifEmpty { own.lastOrNull { it.type == "turn/diff/updated" }
                ?.takeIf { items.indexOfFirst { item -> item.turnId == turn } >= start }?.let(::listOf).orEmpty() }
            changed.flatMap(::activityFiles).forEach { file -> file.path.replace('\\', '/').takeIf(String::isNotBlank)?.let(files::add) }
        }
        val commands = unseen.filter { it.type == "commandExecution" && (it.complete || exit(it) != null) }
        fun state(turn: String): RecapTurn? {
            val status = timeline.turns[turn]?.status
            return when {
                status == "failed" -> RecapTurn.Failed
                status == "interrupted" -> RecapTurn.Interrupted
                turn == timeline.activeTurn || status == "inProgress" -> RecapTurn.Running
                status == "completed" || turn in timeline.completedTurns -> RecapTurn.Finished
                else -> null
            }
        }
        val turns = unseen.map { it.turnId }.distinct()
        return RecapSummary((span.back - span.left).coerceAtLeast(0), files.toList(), commands.size,
            commands.count { command -> exit(command).let { it != null && it != 0 } && !ConversationTerminals.stoppedByReader(command) },
            turns.count { state(it) == RecapTurn.Finished }, turns.lastOrNull()?.let(::state), unseen.count { it.complete }, unseen.map { it.key })
    }

    /**
     * [span] once the conversation has been read again: it ends with what is on record now. Null when nothing came
     * of the absence, and then nothing that happens later is told as if it had.
     */
    fun settled(timeline: NativeTimeline, span: RecapSpan): RecapSpan? {
        val open = span.copy(until = null)
        return summary(timeline, open)?.let { open.copy(until = timeline.items.values.lastOrNull()?.key) }
    }

    /**
     * The row to take up reading at: the one holding the earliest item not seen. A fold holds its items as well as
     * the rows it opens into; where both hold the same item the row inside the fold is the place.
     */
    fun row(rows: List<TranscriptRow>, summary: RecapSummary): String? {
        val order = HashMap<String, Int>(summary.unseen.size * 2)
        summary.unseen.forEachIndexed { index, key -> order[key] = index }
        var best: TranscriptRow? = null
        var earliest = Int.MAX_VALUE
        for (row in rows) {
            val first = row.items.minOfOrNull { order[it.key] ?: Int.MAX_VALUE } ?: continue
            if (first < earliest || (first == earliest && first != Int.MAX_VALUE && best?.kind == TranscriptKind.Process)) { best = row; earliest = first }
        }
        return best?.key?.takeIf { earliest != Int.MAX_VALUE }
    }
}
