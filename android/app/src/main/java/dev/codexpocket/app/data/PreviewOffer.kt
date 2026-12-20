package dev.codexpocket.app.data

/** The page a swipe from the conversation would open, and how the phone came to know of it. */
data class PreviewOffer(val port: Int, val source: Source) {
    enum class Source {
        /** A terminal the conversation left running serves it. */
        Serving,
        /** Codex wrote its address in what it last said, and the computer answered there. */
        Mentioned,
        /** It was looked at from this conversation before. */
        Last
    }
}

object PreviewOffers {
    /** How many of the conversation's latest turns are read for an address: older words are about servers long gone. */
    const val TURNS = 2
    /** How long before each time the computer is asked whether the page is there: a server takes a moment to listen. */
    val PROBES = listOf(900L, 2_500L, 5_000L)

    /**
     * The ports Codex's latest words name on the computer itself, the last named first. A server Codex started
     * detached is no terminal of its own (`Start-Process`, `nohup`), so its address in the answer is all there is.
     * Only finished messages are read: half an address is another port.
     */
    fun mentioned(timeline: NativeTimeline): List<Int> {
        val turns = LinkedHashSet<String>()
        for (item in timeline.items.values.toList().asReversed()) { if (turns.size == TURNS && item.turnId !in turns) break; turns += item.turnId }
        return timeline.items.values.filter { it.turnId in turns && it.type == "agentMessage" && it.complete && it.text.isNotBlank() }
            .asReversed().flatMap { ConversationTerminals.ports(it.text).asReversed() }.distinct().take(3)
    }

    /** A running terminal's page first, then one Codex named that [found] says is there, then the one last looked at. */
    fun offer(served: Int?, mentioned: List<Int>, found: Int?, last: Int?): PreviewOffer? = when {
        served != null -> PreviewOffer(served, PreviewOffer.Source.Serving)
        found != null && found in mentioned -> PreviewOffer(found, PreviewOffer.Source.Mentioned)
        last != null -> PreviewOffer(last, PreviewOffer.Source.Last)
        else -> null
    }

    /** The page to ask the computer about before it is pointed out: one that is not known to be there yet. */
    fun candidate(served: Int?, mentioned: List<Int>): Int? = served ?: mentioned.firstOrNull()

    /** [turn] ended well and changed files: the page the conversation serves is worth another look. */
    fun changed(timeline: NativeTimeline, turn: String): Boolean = timeline.turns[turn]?.status == "completed" && timeline.items.values.any { item ->
        item.turnId == turn && edited(item)
    }

    /** [item] records files that were changed. */
    fun edited(item: TimelineItem): Boolean = when (item.type) {
        "fileChange" -> item.complete && item.status !in setOf("failed", "declined", "interrupted", "inProgress") && item.raw.array("changes").isNotEmpty()
        "turn/diff/updated" -> item.diff.isNotBlank()
        else -> false
    }
}
