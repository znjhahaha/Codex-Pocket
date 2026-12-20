package dev.codexpocket.app.data

/** A message of the open conversation that says what is looked for: its own key, and the row of the transcript that shows it. */
data class FindMatch(val item: String, val row: String)

/**
 * A find in the open conversation: the words looked for, the messages that say them in the transcript's order, and
 * the one the reader is at ([current], -1 where there is none).
 */
data class FindResult(val query: String = "", val matches: List<FindMatch> = emptyList(), val current: Int = -1) {
    val match: FindMatch? get() = matches.getOrNull(current)
}

/** What a find says of the pages the phone has not read: nothing, that it can look further back, that it is doing so, or that there is no further. */
enum class FindOlder { None, Offered, Reading, Exhausted }

object ConversationFinds {
    /** Fewer characters than this are not looked for, as on the computer's own search. */
    const val MIN_CHARACTERS = 2
    /** Typing is waited out this long before the conversation is read through. */
    const val DEBOUNCE_MILLIS = 150L

    /** What is looked for in [text] as typed, or null while it is too short. A keyboard's space after a word is not part of it. */
    fun query(text: String): String? = text.trim().takeIf { it.codePointCount(0, it.length) >= MIN_CHARACTERS }

    private fun fold(c: Char) = if (c in 'A'..'Z') c + 32 else c

    /** Whether [text] says [words]. ASCII letters are the same whatever their case; everything else is as written. */
    fun says(text: String, words: String): Boolean {
        if (words.isEmpty()) return true
        val first = fold(words[0])
        for (start in 0..text.length - words.length) {
            if (fold(text[start]) != first) continue
            var at = 1
            while (at < words.length && fold(text[start + at]) == fold(words[at])) at++
            if (at == words.length) return true
        }
        return false
    }

    /** What the computer's search reads too: what was asked and what was answered, not what tools put out nor reasoning. */
    fun searched(item: TimelineItem) = item.type == "userMessage" || item.type == "agentMessage"

    /**
     * The messages among [rows] that say [query], each once, in the transcript's order. A fold holds its messages as
     * well as the rows it opens into; where both hold one, the row inside the fold is its place.
     */
    fun matches(rows: List<TranscriptRow>, query: String): List<FindMatch> {
        val found = LinkedHashMap<String, FindMatch>()
        val folded = HashSet<String>()
        for (row in rows) for (item in row.items) {
            if (!searched(item)) continue
            val key = item.key
            if (key in found) { if (row.kind != TranscriptKind.Process && folded.remove(key)) found[key] = FindMatch(key, row.key) }
            else if (says(item.text, query)) { found[key] = FindMatch(key, row.key); if (row.kind == TranscriptKind.Process) folded += key }
        }
        return found.values.toList()
    }

    /** The row that shows [item]: one inside an opened fold rather than the fold, which holds the item as well. */
    fun row(rows: List<TranscriptRow>, item: String): String? {
        var fold: String? = null
        for (row in rows) if (row.items.any { it.key == item }) { if (row.kind != TranscriptKind.Process) return row.key; if (fold == null) fold = row.key }
        return fold
    }

    /**
     * The match to begin at: the first whose row is at or after [first], the place in [keys] of the first row on
     * screen; with none there, the last, which is then the nearest above. -1 where there are no matches.
     */
    fun nearest(matches: List<FindMatch>, keys: List<String>, first: Int): Int {
        if (matches.isEmpty()) return -1
        val places = HashMap<String, Int>(keys.size * 2)
        keys.forEachIndexed { index, key -> places[key] = index }
        return matches.indexOfFirst { (places[it.row] ?: -1) >= first }.takeIf { it >= 0 } ?: matches.lastIndex
    }

    /**
     * [old] once the conversation has been read through for [query]. The same words keep the message the reader is at,
     * wherever it now stands among the matches; other words, and a message that is no longer there, begin at
     * [nearest], which is asked for only then.
     */
    fun found(old: FindResult, query: String, matches: List<FindMatch>, nearest: () -> Int): FindResult {
        if (query == old.query) old.match?.let { at -> matches.indexOfFirst { it.item == at.item }.takeIf { it >= 0 }?.let { return FindResult(query, matches, it) } }
        return FindResult(query, matches, if (matches.isEmpty()) -1 else nearest().coerceIn(0, matches.lastIndex))
    }

    /**
     * Whether the transcript goes to the match of [next]. It does for other words and for a message found because the
     * reader [asked] to look further back; what changes by itself under the same words (a reply being written, a
     * page read) moves nothing.
     */
    fun moves(old: FindResult, next: FindResult, asked: Boolean): Boolean =
        next.match != null && (next.query != old.query || (asked && next.match?.item != old.match?.item))

    /** The match after the current one, or before it; past either end it comes round to the other. */
    fun step(result: FindResult, forward: Boolean): FindResult {
        val size = result.matches.size
        if (size == 0) return result
        val next = if (result.current !in 0 until size) (if (forward) 0 else size - 1) else (result.current + (if (forward) 1 else size - 1)) % size
        return result.copy(current = next)
    }

    /**
     * What is said of older pages. [more] is that the phone can read one; reading and the end are only said to a
     * reader who [asked] for more, since a conversation reads older pages for other reasons too.
     */
    fun older(more: Boolean, reading: Boolean, exhausted: Boolean, asked: Boolean): FindOlder = when {
        reading && asked -> FindOlder.Reading
        exhausted -> if (asked) FindOlder.Exhausted else FindOlder.None
        more -> FindOlder.Offered
        else -> FindOlder.None
    }
}
