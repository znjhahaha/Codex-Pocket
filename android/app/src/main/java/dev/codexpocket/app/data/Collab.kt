package dev.codexpocket.app.data

import kotlinx.serialization.json.*

/** Said by a helper that links conversations: one handed on to another agent, or given a task by another. */
const val CollabCapability = "collab.v1"
/** A notification of the helper's own: a link as it now stands (`params.link`). */
const val CollabChanged = "collab/changed"
/** A `codex/event` of another agent's runtime: what one of its conversations takes after a slash. */
const val AgentCommandsUpdated = "thread/agentCommands/updated"
/** Said by a helper that can stop an agent's background program. */
const val AgentStopCapability = "agents/stop"

/**
 * A command an agent's session takes after a slash, as the agent lists it (`agentCommands` of a `thread`, and
 * `thread/agentCommands/updated`). Its name and what it says of itself are the agent's, shown as given; [hint] is what
 * it wants after its name, where it wants anything.
 */
data class AgentCommand(val name: String, val description: String = "", val hint: String? = null) {
    companion object {
        fun list(raw: JsonElement?): List<AgentCommand> = (raw as? JsonArray).orEmpty().mapNotNull { (it as? JsonObject)?.let { o ->
            val name = o.string("name").trim().removePrefix("/").takeIf { said -> said.isNotEmpty() && said.length <= 64 && said.none(Char::isWhitespace) } ?: return@let null
            AgentCommand(name, o.string("description").trim(), o.string("hint").trim().takeIf(String::isNotEmpty))
        } }.distinctBy { it.name }
    }
}

/** These, with what [chat] was just said to take: nothing for one of Codex's, nothing where its agent lists none. */
internal fun Map<ThreadKey, List<AgentCommand>>.holding(chat: ChatEntity, commands: List<AgentCommand>): Map<ThreadKey, List<AgentCommand>> =
    if (commands.isEmpty() || chat.isCodex) this - chat.key else this + (chat.key to commands)

/** What the agent of [chat] takes after a slash, where it is another agent's and that agent lists anything. */
fun PocketState.agentCommandsFor(chat: ChatEntity? = selected): List<AgentCommand> = chat?.takeUnless { it.isCodex }?.let { agentCommands[it.key] }.orEmpty()

/** One end of a link: a conversation, whose it is (`codex` or another agent's id), and what the two are called. */
data class CollabEnd(val store: String, val thread: String, val agent: String, val name: String, val title: String) {
    /** False while the conversation at this end has not been begun. */
    val begun get() = thread.isNotEmpty() && store.isNotEmpty()
    fun key(computerId: String) = ThreadKey(computerId, store, thread)
    fun isOf(chat: ChatEntity?) = chat != null && begun && chat.key.nativeId == thread && chat.key.configStoreId == store
}

/**
 * Two conversations that work together, as the computer keeps them. `handoff`: [to] goes on with the work of [from].
 * `delegate`: [to] does a task for [from], given by its reader (`by` is `user`) or by its agent itself (`agent`).
 * [status] is how the far end stands: `starting`, `running`, `waiting` (on the reader), `completed`, `failed`,
 * `interrupted`; [result] is what its turn ended on, and [error] why it could not be begun, as a refusal's code.
 */
data class CollabLink(val id: String, val kind: String, val by: String, val from: CollabEnd, val to: CollabEnd, val note: String, val status: String,
    val turn: String? = null, val result: String? = null, val error: String? = null, val createdAt: Long = 0, val updatedAt: Long = 0) {
    val handoff get() = kind == "handoff"
    val underWay get() = status in setOf("starting", "running", "waiting")
    companion object {
        private fun end(o: JsonObject) = CollabEnd(o.string("store"), o.string("thread"), o.string("agent").ifBlank { CodexAgent },
            o.string("name").ifBlank { agentDisplayName(o.string("agent")) }, o.string("title"))
        fun from(raw: JsonElement?): CollabLink? {
            val o = raw as? JsonObject ?: return null
            val id = o.string("id").takeIf(String::isNotBlank) ?: return null
            val kind = o.string("kind").takeIf { it == "handoff" || it == "delegate" } ?: return null
            fun text(key: String) = o.string(key).takeIf(String::isNotBlank)
            return CollabLink(id, kind, o.string("by", "user"), end(o.obj("from")), end(o.obj("to")), o.string("note"), o.string("status", "starting"),
                text("turn"), text("result"), text("error"), o.number("createdAt"), o.number("updatedAt"))
        }
        fun list(raw: JsonElement?): List<CollabLink> = (raw as? JsonArray).orEmpty().mapNotNull(::from).distinctBy { it.id }
    }
}

/**
 * These with [link] as it now stands, in the order they were begun. A link never goes back to being about to start:
 * the notice of its start may reach the phone after the answer that says it has begun, and is then the older news.
 */
internal fun List<CollabLink>.holding(link: CollabLink): List<CollabLink> {
    val known = firstOrNull { it.id == link.id } ?: return this + link
    if (link.status == "starting" && known.status != "starting") return this
    return map { if (it.id == link.id) link else it }
}

/** Whether conversations can be linked at all: the computer says it can, and tells this phone of other agents. */
val PocketState.collaborates get() = CollabCapability in capabilities && hostsAgents

/**
 * The links of [chat], newest first: those that lead away from it (what it was handed on to, the tasks it gave) and
 * the one that led to it. A link whose far end could not be begun is shown where it was asked for.
 */
fun PocketState.collabFor(chat: ChatEntity? = selected): List<CollabLink> =
    if (chat == null) emptyList() else collab.filter { it.from.isOf(chat) || it.to.isOf(chat) }.sortedByDescending { it.createdAt }

/**
 * Whether [chat] can be handed on or give a task now: it is on a computer that links conversations, it is reached,
 * it is an ordinary conversation, and something has been said in it or is about to be.
 */
fun PocketState.canCollaborate(chat: ChatEntity? = selected): Boolean {
    if (chat == null || !collaborates || !online || chat.archived || chat.isSubagent || collabPending) return false
    // One of Codex's shown from what was saved is read by any Codex runtime of its store; any other is where it runs.
    return runtimes.any { it.online && (it.id == chat.runtimeId || chat.isCodex && it.isCodex && chat.runtimeId == "history:${it.configStoreId}") }
}

/** The agents a conversation can be handed to or given to: Codex, then every other agent the computer can run. */
fun PocketState.collabAgents(): List<Pair<String, String>> =
    listOf(CodexAgent to agentDisplayName(CodexAgent)) + agents.filter { it.installed && it.reason != AgentUnavailableException.AdapterMissing }.map { it.id to it.name }

/**
 * What Pocket put ahead of the message that begins a conversation another one led to: who it comes from ([from], the
 * agent [agent]), what that conversation is called, and what was carried over. It is context for the agent, not the
 * reader's words, and is shown as where the conversation comes from.
 */
data class PocketContext(val kind: String, val from: String, val agent: String, val title: String, val body: String,
    /** In a team (`team`): which message of the reader's this was begun by, who asked (`user`, `lead`, a member), and which member it is for. */
    val dispatch: String = "", val by: String = "", val member: String = "",
    /** In a team: the chain this belongs to and how deep in it, what is asked for (`review`, or `conclude` of the lead), and whose work a review is of. */
    val chain: String = "", val depth: Int = 0, val intent: String = "", val of: String = "") {
    /** The turn Pocket begins for a team's lead once the members it started have finished: nobody's words. */
    val concludes get() = team && intent == "conclude"
    val handoff get() = kind == "handoff"
    val task get() = kind == "task"
    val team get() = kind == "team"
    companion object {
        const val OPEN = "<pocket-context"
        const val CLOSE = "</pocket-context>"
        private val attribute = Regex("""(\w+)="([^"]*)"""")
        /** The context a message is led by and the message without it; null where it is led by none. */
        fun split(text: String): Pair<PocketContext, String>? {
            val trimmed = text.trimStart()
            if (!trimmed.startsWith(OPEN)) return null
            val head = trimmed.indexOf('>')
            val end = trimmed.indexOf(CLOSE)
            if (head < 0 || end < head) return null
            val said = attribute.findAll(trimmed.substring(OPEN.length, head)).associate { it.groupValues[1] to it.groupValues[2] }
            val context = PocketContext(said["kind"].orEmpty(), said["from"].orEmpty(), said["agent"].orEmpty().ifBlank { CodexAgent }, said["title"].orEmpty(),
                trimmed.substring(head + 1, end).trim(), said["dispatch"].orEmpty(), said["by"].orEmpty(), said["member"].orEmpty(),
                said["chain"].orEmpty(), said["depth"]?.toIntOrNull() ?: 0, said["intent"].orEmpty(), said["of"].orEmpty())
            return context to trimmed.substring(end + CLOSE.length).trimStart()
        }
        /** [text] without the context Pocket put ahead of it. */
        fun strip(text: String): String = split(text)?.second ?: text
    }
}

/** What is said after an agent's background program was asked to stop. An agent's name is shown as given. */
object AgentStopNotice {
    fun stopped(name: String) = "已停止 $name 的后台；再发消息时会重新启动"
    fun busy(name: String) = "$name 正在工作，等这一轮结束后再停"
    fun failed(name: String) = "没能停止 $name 的后台"
}
