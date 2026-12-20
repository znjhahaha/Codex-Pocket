package dev.codexpocket.app.data

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** A message that says what was searched for: one line around the match, and where the message is. */
data class ContentHit(val role: String, val snippet: String, val start: Int, val end: Int,
    val turnId: String? = null, val itemId: String? = null, val at: Long = 0)

/** A conversation in which something said matches, as the computer found it. */
data class ContentMatch(val key: ThreadKey, val runtimeId: String, val source: String, val title: String, val cwd: String,
    val updatedAt: Long, val archived: Boolean, val hits: List<ContentHit>, val hitCount: Int,
    /** Whose conversation it is: Codex's, or another agent's the computer read from that agent's own record. */
    val agent: String = CodexAgent)

/**
 * What the computer found said in conversations. [query] is what is being looked for; [matches] are of the last
 * answer and stay while the next one is on its way. [truncated] says the computer stopped before it had read
 * everything, [more] that it can go on from where it stopped.
 */
data class ContentSearchState(val query: String = "", val archived: Boolean = false, val matches: List<ContentMatch> = emptyList(),
    val loading: Boolean = false, val truncated: Boolean = false, val more: Boolean = false)

/** Where a conversation is to be opened: the message a search found in it. */
data class ConversationJump(val key: ThreadKey, val role: String, val query: String, val turnId: String? = null,
    val itemId: String? = null, val serial: Long = 0) {
    /**
     * The message in what the phone holds of the conversation: by its own name, else (a runtime may number the items
     * of a turn differently from the saved history) the message of that turn that says the words.
     */
    fun find(timeline: NativeTimeline): TimelineItem? {
        val type = if (role == "user") "userMessage" else "agentMessage"
        val messages = timeline.items.values.filter { it.type == type }
        if (itemId != null) messages.firstOrNull { it.itemId == itemId && (turnId == null || it.turnId == turnId) }?.let { return it }
        return when {
            turnId != null -> messages.lastOrNull { it.turnId == turnId && it.text.contains(query, ignoreCase = true) }
            itemId == null -> messages.lastOrNull { it.text.contains(query, ignoreCase = true) }
            else -> null
        }
    }
}

/** The computer counts a snippet's characters whole; a Kotlin string counts an emoji as two. */
internal fun contentHit(o: JsonObject): ContentHit? {
    val snippet = o.string("snippet")
    if (snippet.isEmpty()) return null
    val points = snippet.codePointCount(0, snippet.length)
    val start = o.number("start").coerceIn(0, points.toLong()).toInt()
    val end = o.number("end").coerceIn(start.toLong(), points.toLong()).toInt()
    return ContentHit(if (o.string("role") == "user") "user" else "assistant", snippet,
        snippet.offsetByCodePoints(0, start), snippet.offsetByCodePoints(0, end),
        o.string("turnId").takeIf(String::isNotBlank), o.string("itemId").takeIf(String::isNotBlank), o.number("at"))
}

internal fun contentMatches(reply: JsonObject, computerId: String): List<ContentMatch> = reply.array("data").mapNotNull { value ->
    val o = value.asObject()
    val store = o.string("configStoreId")
    val hits = o.array("hits").mapNotNull { contentHit(it.asObject()) }
    if (store.isBlank() || o.string("id").isBlank() || hits.isEmpty()) return@mapNotNull null
    ContentMatch(ThreadKey(computerId, store, o.string("id")), o.string("runtimeId", "history:$store"), o.string("source", "desktop"),
        o.string("name"), o.string("cwd"), o.number("updatedAt"), o.flag("archived"), hits.take(ContentSearch.HITS),
        o.number("hitCount", hits.size.toLong()).toInt().coerceAtLeast(hits.size), o.string("agent").ifBlank { CodexAgent })
}

/** A conversation the computer stopped in the middle of comes again when it goes on: one row keeps both parts. */
internal fun mergeContentMatches(shown: List<ContentMatch>, next: List<ContentMatch>): List<ContentMatch> {
    val rows = LinkedHashMap<ThreadKey, ContentMatch>()
    shown.forEach { rows[it.key] = it }
    next.forEach { row ->
        val old = rows[row.key]
        rows[row.key] = if (old == null) row else old.copy(
            hits = (old.hits + row.hits.filter { hit -> hit.itemId == null || old.hits.none { it.itemId == hit.itemId && it.turnId == hit.turnId } }).take(ContentSearch.HITS),
            hitCount = old.hitCount + row.hitCount)
    }
    return rows.values.toList()
}

/**
 * Asks the computer what was said, as the search field changes. Typing is waited out for [debounceMillis]; a new
 * query takes the place of the one before it, whose answer is then dropped. A request already sent is never
 * cancelled (cancelling an admitted request can close the whole connection): the computer ends the older search
 * itself when the newer one arrives. Nothing is asked of a computer that does not advertise [CAPABILITY].
 * The computer stops reading when its time for one request is up, long before a large history is read through: it is
 * asked to go on by itself, [ROUNDS] requests in all, before the reader has to ask. What it finds is shown as it comes.
 */
internal class ContentSearch(
    private val scope: CoroutineScope,
    private val available: () -> Boolean,
    private val computer: () -> String,
    private val request: suspend (JsonObject) -> JsonObject,
    private val debounceMillis: Long = DEBOUNCE_MILLIS,
    private val pause: suspend (Long) -> Unit = { delay(it) },
) {
    private val _state = MutableStateFlow(ContentSearchState())
    val state: StateFlow<ContentSearchState> = _state.asStateFlow()
    private val gate = Any()
    private var job: Job? = null
    private var generation = 0L
    private var cursor: JsonElement? = null
    private var failed = false

    fun search(text: String, archived: Boolean) = synchronized(gate) {
        val query = text.trim()
        if (!available() || query.codePointCount(0, query.length) !in MIN_CHARACTERS..MAX_CHARACTERS) { clear(); return@synchronized }
        val shown = _state.value
        if (shown.query == query && shown.archived == archived && !failed) return@synchronized
        val round = start()
        _state.value = shown.copy(query = query, archived = archived, matches = if (shown.archived == archived) shown.matches else emptyList(),
            loading = true, truncated = false, more = false)
        job = scope.launch { pause(debounceMillis); read(round, query, archived, null) }
    }

    /** Goes on from where the computer stopped, or to its next page. */
    fun more() = synchronized(gate) {
        val shown = _state.value
        val from = cursor
        if (!shown.more || shown.loading || from == null || !available()) return@synchronized
        val round = start()
        cursor = from
        _state.value = shown.copy(loading = true)
        job = scope.launch { read(round, shown.query, shown.archived, from) }
    }

    fun clear() = synchronized(gate) {
        start()
        _state.value = ContentSearchState()
    }

    private fun start(): Long {
        job?.cancel()
        job = null
        cursor = null
        failed = false
        return ++generation
    }

    private suspend fun read(round: Long, query: String, archived: Boolean, from: JsonElement?) {
        val computerId = computer()
        var at = from
        repeat(ROUNDS) { asked ->
            val reply = try {
                // In the repository's own lifetime: this coroutine can be replaced while the request is on its way.
                scope.async {
                    request(buildJsonObject { put("query", query); put("archived", archived); put("limit", LIMIT); at?.let { put("cursor", it) } })
                }.await()
            } catch (cancelled: CancellationException) { throw cancelled }
            catch (_: Exception) {
                synchronized(gate) {
                    if (round != generation) return
                    failed = true
                    cursor = at
                    _state.update { it.copy(loading = false) }
                }
                return
            }
            synchronized(gate) {
                if (round != generation || computer() != computerId) return
                val found = contentMatches(reply, computerId)
                cursor = reply["nextCursor"]?.takeUnless { it is JsonNull }
                val truncated = reply.flag("truncated")
                val goesOn = truncated && cursor != null && asked < ROUNDS - 1
                _state.update { it.copy(matches = if (at == null) found else mergeContentMatches(it.matches, found), loading = goesOn,
                    truncated = truncated, more = cursor != null) }
                if (!goesOn) return
                at = cursor
            }
        }
    }

    companion object {
        const val CAPABILITY = "threads.search.v1"
        const val DEBOUNCE_MILLIS = 300L
        const val MIN_CHARACTERS = 2
        const val MAX_CHARACTERS = 200
        const val LIMIT = 30
        /** Requests one search, or one "go on", makes of a computer that keeps stopping for its time. */
        const val ROUNDS = 4
        const val HITS = 3
    }
}
