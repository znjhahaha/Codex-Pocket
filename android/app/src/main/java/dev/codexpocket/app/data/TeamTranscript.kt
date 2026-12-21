package dev.codexpocket.app.data

/**
 * One turn of a member, as it stands in the one conversation: who it is, what it was asked and by whom, and the rows
 * of what it did, as its own conversation would show them. [said] is the row of what the reader wrote; it is shown by
 * the first ([leads]) of the members that message addressed, so the words are read once.
 */
data class TeamBlock(val key: String, val member: TeamMember, val thread: ThreadKey, val turn: String, val startedAt: Long, val ask: TeamAsk?,
    val leads: Boolean, val said: TranscriptRow?, val rows: List<TranscriptRow>, val running: Boolean,
    /** How the turn ended, as its conversation says it (`completed`, `interrupted`, `failed`); empty while it is not known. */
    val status: String = "") {
    /** Who asked, where it was not the reader: `lead`, or another member by name. */
    val askedBy get() = ask?.takeUnless { it.byReader }?.by
    /** A turn that is over and answered nothing: it was stopped, or it failed. Its block says which, or it would be a name and nothing under it. */
    val unanswered get() = !running && rows.none { it.kind == TranscriptKind.Answer } && status in setOf("interrupted", "failed")
}

/** One thing in a conversation with a team: a row of the conversation itself, or a turn of one of its members. */
sealed interface TeamEntry {
    val key: String
    data class Row(val row: TranscriptRow) : TeamEntry { override val key get() = row.key }
    data class Block(val block: TeamBlock) : TeamEntry { override val key get() = block.key }
}

object TeamTranscript {
    private const val Unknown = Long.MAX_VALUE / 2

    /**
     * The members' turns, oldest first. [rows] are each member's own rows. A turn whose start is not known yet (it was
     * begun a moment ago and has only been heard of) is the newest there is.
     */
    fun blocks(room: TeamRoom, computerId: String, timelines: Map<ThreadKey, NativeTimeline>, rows: Map<ThreadKey, List<TranscriptRow>>): List<TeamBlock> {
        val found = room.members.filter { it.begun }.flatMap { member ->
            val thread = member.key(computerId)
            val timeline = timelines[thread] ?: return@flatMap emptyList()
            val turns = LinkedHashMap<String, MutableList<TranscriptRow>>()
            rows[thread].orEmpty().forEach { row -> row.items.firstOrNull()?.turnId?.takeIf(String::isNotBlank)?.let { turns.getOrPut(it) { mutableListOf() } += row } }
            turns.entries.mapIndexed { order, (turn, own) ->
                val said = own.firstOrNull { it.kind == TranscriptKind.User }
                val ask = said?.items?.firstOrNull()?.let { PocketContext.split(it.text) }?.let { (context, words) -> TeamAsk.of(context, words) }
                val started = timeline.turns[turn]?.startedAtMs?.takeIf { it > 0 } ?: (Unknown + order)
                TeamBlock("team:${thread.encoded}:$turn", member, thread, turn, started, ask, false, said.takeIf { ask != null },
                    if (ask != null) own.filterNot { it === said } else own, timeline.activeTurn == turn && turn !in timeline.completedTurns,
                    timeline.turns[turn]?.status.orEmpty())
            }
        }.sortedBy { it.startedAt }
        val shown = mutableSetOf<String>()
        return found.map { block -> if (block.ask?.byReader == true && shown.add(block.ask.dispatch.ifBlank { block.key })) block.copy(leads = true) else block }
    }

    /**
     * The conversation's own rows and its members' turns in the order they were begun. A member's turn stands after the
     * rows of the lead's turn that was under way when it began, and never in the middle of one.
     */
    fun merge(rows: List<TranscriptRow>, lead: NativeTimeline, blocks: List<TeamBlock>): List<TeamEntry> {
        if (blocks.isEmpty()) return rows.map(TeamEntry::Row)
        val out = ArrayList<TeamEntry>(rows.size + blocks.size)
        var next = 0
        var turn: String? = null
        var time = 0L
        rows.forEach { row ->
            val own = row.items.firstOrNull()?.turnId
            if (own != turn) {
                turn = own
                time = lead.turns[own]?.startedAtMs?.takeIf { it > 0 } ?: time
                while (next < blocks.size && blocks[next].startedAt < time) out += TeamEntry.Block(blocks[next++])
            }
            out += TeamEntry.Row(row)
        }
        while (next < blocks.size) out += TeamEntry.Block(blocks[next++])
        return out
    }

    /** What the reader said to members of the conversation [lead] that no member's turn tells of yet. */
    fun unsent(outgoing: List<TeamOutgoing>, lead: ThreadKey, blocks: List<TeamBlock>): List<TeamOutgoing> = outgoing.filter { sent ->
        sent.lead == lead && blocks.none { block ->
            val ask = block.ask ?: return@none false
            ask.byReader && (if (sent.dispatch != null) ask.dispatch == sent.dispatch else ask.text.trim() == sent.text && block.startedAt >= sent.at - 5_000)
        }
    }
}
