package dev.codexpocket.app.data

import kotlinx.serialization.json.*

/** The computer lists the sessions its other agents keep of their own and brings one in (`agents/history/list`, `agents/history/import`). */
const val HistoryImportCapability = "agents.history.import"

/** Whether this computer brings in the sessions another agent keeps, begun outside Pocket. */
val PocketState.historyImport get() = hostsAgents && HistoryImportCapability in capabilities

/**
 * A session an agent keeps of its own, as the computer lists it: the folder it was in, what it is called, when it last
 * changed (in seconds), and where it already stands here: a conversation ([threadId]), and in a team ([team]) the
 * conversation of a member ([member]) or, with no member, the one that leads it.
 */
data class HistorySession(val sessionId: String, val cwd: String, val title: String, val updatedAt: Long, val threadId: String? = null,
    val team: String? = null, val member: String? = null) {
    /** It is a conversation here already: bringing it in again only finds that one. */
    val here get() = threadId != null
    companion object {
        fun from(raw: JsonElement?): HistorySession? {
            val o = raw as? JsonObject ?: return null
            val id = o.string("sessionId").takeIf(String::isNotBlank) ?: return null
            val cwd = o.string("cwd").takeIf(String::isNotBlank) ?: return null
            fun text(key: String) = o.string(key).takeIf(String::isNotBlank)
            return HistorySession(id, cwd, historyTitle(o.string("title")).orEmpty(), o.number("updatedAt").coerceAtLeast(0), text("threadId"), text("team"), text("member"))
        }
    }
}

/** One page of an agent's sessions, newest first, where the next begins, and the config store its conversations here are in. */
data class HistoryPage(val agent: String, val sessions: List<HistorySession>, val next: String?, val store: String = "") {
    companion object {
        fun from(agent: String, raw: JsonObject) = HistoryPage(agent, raw.array("data").mapNotNull(HistorySession::from).distinctBy { it.sessionId },
            raw.string("nextCursor").takeIf(String::isNotBlank), raw.string("configStoreId"))
    }
}

/** What became of the sessions asked to be brought in: how many came, and why each of the others did not. */
data class HistoryOutcome(val brought: Int, val failed: List<String>)

/** How far back the sessions shown go. */
enum class HistorySpan(val label: String, val seconds: Long?) {
    Today("今天", 86_400), Week("7 天", 7 * 86_400), Month("30 天", 30 * 86_400), All("全部", null)
}

/** A session's title as it is sent back with it: on one line, at most 1024 characters, none where it says nothing. */
fun historyTitle(title: String): String? = buildString { title.forEach { append(if (it.isISOControl() || it.isWhitespace()) ' ' else it) } }
    .split(' ').filter(String::isNotEmpty).joinToString(" ").take(1024).trim().takeIf(String::isNotEmpty)

/** A folder as one name however it was spelled: what two sessions are compared by to be of one project. */
fun historyPlace(cwd: String): String = cwd.replace('\\', '/').trimEnd('/').lowercase()

/**
 * The sessions of [all] the filters leave: of the project at [cwd] (any where none), changed within [span] of [now]
 * (seconds), whose title or folder holds [query], and, unless [here] asks for them too, none that is a conversation
 * here already. Newest first.
 */
fun historyShown(all: List<HistorySession>, cwd: String?, span: HistorySpan, query: String, here: Boolean, now: Long): List<HistorySession> {
    val words = query.trim().lowercase()
    val since = span.seconds?.let { now - it }
    return all.filter { session ->
        (cwd == null || historyPlace(session.cwd) == historyPlace(cwd)) && (since == null || session.updatedAt >= since) && (here || !session.here) &&
            (words.isEmpty() || session.title.lowercase().contains(words) || session.cwd.lowercase().contains(words))
    }.sortedByDescending { it.updatedAt }
}

/** The projects the sessions of [all] were in, the most used first, each by its folder as it was first spelled. */
fun historyProjects(all: List<HistorySession>): List<String> = all.groupBy { historyPlace(it.cwd) }.values
    .sortedWith(compareByDescending<List<HistorySession>> { it.size }.thenByDescending { group -> group.maxOf { it.updatedAt } }).map { it.first().cwd }
