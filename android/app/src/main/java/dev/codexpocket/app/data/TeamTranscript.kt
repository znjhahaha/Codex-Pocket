package dev.codexpocket.app.data

/**
 * One turn of a member, as it stands in the one conversation: who it is, what it was asked and by whom, and the rows
 * of what it did, as its own conversation would show them. [said] is the row of what the reader wrote; it is shown by
 * the first ([leads]) of the members that message addressed, so the words are read once.
 */
data class TeamBlock(val key: String, val member: TeamMember, val thread: ThreadKey, val turn: String, val startedAt: Long, val ask: TeamAsk?,
    val leads: Boolean, val said: TranscriptRow?, val rows: List<TranscriptRow>, val running: Boolean,
    /** How the turn ended, as its conversation says it (`completed`, `interrupted`, `failed`); empty while it is not known. */
    val status: String = "", val elapsedMs: Long? = null) {
    /** Who asked, where it was not the reader: `lead`, or another member by name. */
    val askedBy get() = ask?.takeUnless { it.byReader }?.by
    /** A turn that is over and answered nothing: it was stopped, or it failed. Its block says which, or it would be a name and nothing under it. */
    val unanswered get() = !running && rows.none { it.kind == TranscriptKind.Answer } && status in setOf("interrupted", "failed")
    /**
     * The round of work this turn belongs to: all that came of one thing said. A computer that does not tell of
     * chains tells which message of the reader's it was; a turn it tells nothing of is a round by itself.
     */
    val round get() = ask?.chain?.takeIf(String::isNotBlank) ?: ask?.dispatch?.takeIf(String::isNotBlank) ?: key
    val review get() = ask?.review == true
    /** What it answered, where it has. */
    val answer get() = rows.lastOrNull { it.kind == TranscriptKind.Answer }?.items?.joinToString("\n\n") { it.text }.orEmpty()
    val ended get() = !running
    val failed get() = !running && status == "failed"
}

/**
 * A round of work: the members' turns that came of one thing said, by the reader to members or by the lead, with
 * the turns members asked of one another along the way. [pending] are members the computer says are at work for it
 * whose turn is yet to be read.
 */
data class TeamRound(val id: String, val blocks: List<TeamBlock>, val pending: List<TeamMember> = emptyList()) {
    /** What the reader wrote that began it, where it was the reader. */
    val said get() = blocks.firstOrNull { it.leads }?.said
    /** Who began it: `user`, `lead`, or (told of only in part) a member. */
    val by get() = blocks.firstOrNull()?.ask?.by ?: "user"
    val members get() = (blocks.map { it.member } + pending).distinctBy { it.name }
    val running get() = pending.isNotEmpty() || blocks.any { it.running }
    /** The members at work in it now, by name. */
    val working get() = (blocks.filter { it.running }.map { it.member.name } + pending.map { it.name }).distinct()
    /** Several took part: it is drawn as one thing, with a head where it parts and a tail where it comes together. */
    val shared get() = members.size > 1
    val review get() = blocks.firstOrNull()?.review == true
    val startedAt get() = blocks.minOfOrNull { it.startedAt } ?: 0L
    /** From its first turn's start to its last turn's end, once all of them have ended and said how long they took. */
    val elapsedMs: Long? get() {
        if (running || blocks.isEmpty() || blocks.any { it.elapsedMs == null || it.startedAt >= TeamTranscript.Unknown }) return null
        return (blocks.maxOf { it.startedAt + (it.elapsedMs ?: 0L) } - startedAt).coerceAtLeast(0L)
    }
    val failed get() = blocks.filter { it.failed || it.unanswered }.map { it.member.name }.distinct()
}

/** One thing in a conversation with a team: a row of the conversation itself, a turn of one of its members, or where a round of several parts and comes together. */
sealed interface TeamEntry {
    val key: String
    data class Row(val row: TranscriptRow) : TeamEntry { override val key get() = row.key }
    /** [round] is the one it belongs to where several took part; a turn that stands alone has none, and shows the reader's words itself. */
    data class Block(val block: TeamBlock, val round: TeamRound? = null) : TeamEntry {
        override val key get() = block.key
        /** Asked by another member in the course of the round, not by whoever began it. */
        val nested get() = round != null && block.askedBy != null && block.askedBy != "lead"
    }
    data class Head(val round: TeamRound) : TeamEntry { override val key get() = "team-round:${round.id}" }
    /** [latest]: nothing has been said in the conversation since, so what comes next is still to be chosen here. */
    data class Tail(val round: TeamRound, val latest: Boolean = false) : TeamEntry { override val key get() = "team-round-end:${round.id}" }
}

object TeamTranscript {
    internal const val Unknown = Long.MAX_VALUE / 2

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
                    timeline.turns[turn]?.status.orEmpty(), timeline.turns[turn]?.elapsedMs)
            }
        }.sortedBy { it.startedAt }
        val shown = mutableSetOf<String>()
        return found.map { block -> if (block.ask?.byReader == true && shown.add(block.ask.dispatch.ifBlank { block.key })) block.copy(leads = true) else block }
    }

    /** The rounds [blocks] make up, in the order they began. [room] says which members are at work for a round with no turn of theirs read yet. */
    fun rounds(blocks: List<TeamBlock>, room: TeamRoom? = null): Map<String, TeamRound> {
        val grouped = LinkedHashMap<String, MutableList<TeamBlock>>()
        blocks.forEach { grouped.getOrPut(it.round) { mutableListOf() } += it }
        return grouped.mapValues { (id, own) ->
            val pending = room?.members.orEmpty().filter { member ->
                val asked = member.asked ?: return@filter false
                member.busy && (asked.chain.ifBlank { asked.id }) == id && own.none { it.member.name == member.name && it.running }
            }
            TeamRound(id, own, pending)
        }
    }

    /**
     * The conversation's own rows and its members' turns in the order they were begun. A member's turn stands after the
     * rows of the lead's turn that was under way when it began, and never in the middle of one. A round several took
     * part in has a head ahead of its first turn and, once all of it has ended, a tail after its last; one the reader
     * folded away ([shut], by round) is its head alone.
     */
    fun merge(rows: List<TranscriptRow>, lead: NativeTimeline, blocks: List<TeamBlock>, room: TeamRoom? = null, shut: Set<String> = emptySet()): List<TeamEntry> {
        if (blocks.isEmpty()) return rows.map(TeamEntry::Row)
        val rounds = rounds(blocks, room)
        val out = ArrayList<TeamEntry>(rows.size + blocks.size + rounds.size * 2)
        fun put(block: TeamBlock) {
            val round = rounds.getValue(block.round)
            if (round.shared && round.blocks.first() === block) out += TeamEntry.Head(round)
            if (round.shared && round.id in shut) return
            out += TeamEntry.Block(block, round.takeIf { it.shared })
            if (!round.running && round.blocks.last() === block) out += TeamEntry.Tail(round)
        }
        var next = 0
        var turn: String? = null
        var time = 0L
        rows.forEach { row ->
            val own = row.items.firstOrNull()?.turnId
            if (own != turn) {
                turn = own
                time = lead.turns[own]?.startedAtMs?.takeIf { it > 0 } ?: time
                while (next < blocks.size && blocks[next].startedAt < time) put(blocks[next++])
            }
            out += TeamEntry.Row(row)
        }
        while (next < blocks.size) put(blocks[next++])
        // Only the tail nothing follows still has something to offer; one of a single turn says nothing else, and goes.
        val last = out.lastIndex
        return out.filterIndexed { index, entry -> entry !is TeamEntry.Tail || entry.round.shared || index == last }
            .let { kept -> kept.mapIndexed { index, entry -> if (entry is TeamEntry.Tail && index == kept.lastIndex) entry.copy(latest = true) else entry } }
    }

    /** What the reader said to members of the conversation [lead] that no member's turn tells of yet. */
    fun unsent(outgoing: List<TeamOutgoing>, lead: ThreadKey, blocks: List<TeamBlock>): List<TeamOutgoing> = outgoing.filter { sent ->
        sent.lead == lead && blocks.none { block ->
            val ask = block.ask ?: return@none false
            ask.byReader && (if (sent.dispatch != null) ask.dispatch == sent.dispatch else ask.text.trim() == sent.text && block.startedAt >= sent.at - 5_000)
        }
    }
}
