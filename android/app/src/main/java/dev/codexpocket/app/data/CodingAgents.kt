package dev.codexpocket.app.data

import kotlinx.serialization.json.*

/** Said by a helper that hosts other coding agents, and by this phone in its hello: one that does not is told of none. */
const val AgentsCapability = "agents.v1"
/** The agent of a runtime or a conversation that names none. */
const val CodexAgent = "codex"
/** A `codex/event` of another agent's runtime: the modes of one of its conversations, after any change of them. */
const val AgentModeUpdated = "thread/agentMode/updated"

private val KnownAgentNames = mapOf(
    CodexAgent to "Codex", "claude" to "Claude Code", "gemini" to "Gemini CLI", "opencode" to "OpenCode", "qwen" to "Qwen Code",
    "copilot" to "GitHub Copilot", "cursor" to "Cursor Agent", "goose" to "Goose", "kiro" to "Kiro", "antigravity" to "Antigravity",
    "kimi" to "Kimi", "cline" to "Cline", "auggie" to "Auggie")

/** An agent as people call it: the computer's name for it, else the known one, else its id. A name is data and is shown untranslated. */
fun agentDisplayName(id: String, given: String? = null): String =
    given?.trim()?.takeIf(String::isNotEmpty) ?: KnownAgentNames[id] ?: id.ifBlank { KnownAgentNames.getValue(CodexAgent) }

/**
 * A coding agent the computer can run beside Codex (`agents/list`); Codex itself is never in that list.
 * These are not the sub-agents of a conversation ([AgentRosterEntry]).
 */
data class AgentInfo(val id: String, val name: String, val installed: Boolean, val online: Boolean,
    val runtimeId: String? = null, val configStoreId: String? = null, val reason: String? = null, val detail: String? = null) {
    companion object {
        fun from(o: JsonObject): AgentInfo? {
            val id = o.string("id").trim().takeIf { it.isNotEmpty() && it != CodexAgent } ?: return null
            fun text(key: String) = o.string(key).takeIf(String::isNotBlank)
            return AgentInfo(id, agentDisplayName(id, text("name")), o.flag("installed"), o.flag("online"),
                text("runtimeId"), text("configStoreId"), text("reason"), text("detail"))
        }
    }
}

val RuntimeInfo.isCodex get() = agent == CodexAgent
val ChatEntity.isCodex get() = agent == CodexAgent

/** Other agents are spoken of only with a helper that hosts them. */
val PocketState.hostsAgents get() = AgentsCapability in capabilities
fun PocketState.agentName(id: String): String =
    agentDisplayName(id, agents.firstOrNull { it.id == id }?.name ?: runtimes.firstOrNull { it.agent == id }?.agentName)
/** Whose conversation this is, where it is not Codex's. */
fun PocketState.agentMark(chat: ChatEntity?): String? = chat?.takeUnless { it.isCodex }?.let { agentName(it.agent) }

/** The one runtime another agent's conversations live in: its own, in the conversation's config store. */
fun PocketState.agentRuntime(chat: ChatEntity): RuntimeInfo? = if (chat.isCodex) null else
    runtimes.firstOrNull { it.online && it.agent == chat.agent && it.configStoreId == chat.key.configStoreId }

/**
 * Whether [method] may be asked for [chat]. Codex is asked as it always was, also for what an older helper never
 * listed; another agent's runtime answers a part of the protocol and is asked only for what it says it answers.
 */
fun PocketState.serves(method: String, chat: ChatEntity?): Boolean {
    if (chat == null) return false
    val runtime = runtimes.firstOrNull { it.id == chat.runtimeId }
    if (chat.isCodex && runtime?.isCodex != false) return true
    return runtime != null && supports(method, runtime)
}

/**
 * One way of working an agent offers for a conversation: how far it goes before it asks (Claude Code calls them
 * permission modes; other agents have their own). Its name and what it says of itself are the agent's, shown as given.
 */
data class AgentMode(val id: String, val name: String, val description: String = "") {
    val skipsConfirmation get() = agentModeSkipsConfirmation(id, name)
}

/**
 * The modes of one conversation with another agent and the one in force: `agentModes` of a `thread` (`thread/start`,
 * `thread/resume`, `thread/read`) and of `thread/agentMode/updated`. An agent that offers none says nothing, and has none.
 */
data class AgentModes(val current: String?, val available: List<AgentMode>) {
    val currentMode get() = available.firstOrNull { it.id == current }
    companion object {
        fun from(raw: JsonElement?): AgentModes? {
            val said = raw as? JsonObject ?: return null
            val available = said.array("available").mapNotNull { (it as? JsonObject)?.let { mode ->
                val id = mode.string("id").trim().takeIf(String::isNotEmpty) ?: return@let null
                AgentMode(id, mode.string("name").trim().ifEmpty { id }, mode.string("description").trim())
            } }.distinctBy { it.id }
            if (available.isEmpty()) return null
            return AgentModes(said.string("current").takeIf { id -> available.any { it.id == id } }, available)
        }
    }
}

/**
 * A mode in which the agent acts without asking first, so that nothing reaches the phone to approve: Claude Code's
 * `bypassPermissions`, and any whose id or name says "bypass" or "yolo". It is said, never refused.
 */
fun agentModeSkipsConfirmation(id: String?, name: String? = null): Boolean =
    listOfNotNull(id, name).any { it.contains("bypass", ignoreCase = true) || it.contains("yolo", ignoreCase = true) }

/** These, with what [chat] was just said to offer: nothing for one of Codex's, nothing where its agent offers none. */
internal fun Map<ThreadKey, AgentModes>.holding(chat: ChatEntity, modes: AgentModes?): Map<ThreadKey, AgentModes> =
    if (modes == null || chat.isCodex) this - chat.key else this + (chat.key to modes)

/** The modes of [chat], where it is another agent's and that agent offers any. */
fun PocketState.agentModesFor(chat: ChatEntity? = selected): AgentModes? = chat?.takeUnless { it.isCodex }?.let { agentModes[it.key] }
/**
 * Whether another mode may be asked for now: the conversation is where its agent runs, that runtime says it takes
 * `agentMode`, and neither a change of mode nor an earlier write of this conversation is still unanswered.
 */
fun PocketState.canSetAgentMode(chat: ChatEntity? = selected): Boolean {
    if (chat == null || !online || chat.archived || chat.isSubagent || chat.key in agentModePending) return false
    if (chat.key == selected?.key && uncertainSend) return false
    val home = agentRuntime(chat)?.takeIf { it.id == chat.runtimeId } ?: return false
    return home.supportsAgentMode && supports("thread/settings/update", home)
}

/**
 * Whether what [method] does is shown for [chat] at all. Codex's conversations show all of it, able or not, as they
 * always did; another agent's show only what its runtime answers, so nothing of Codex's stands there switched off.
 */
fun PocketState.offers(method: String, chat: ChatEntity? = selected): Boolean = chat == null || chat.isCodex || serves(method, chat)

/** Another agent that could not take a conversation. [agent] is its name as shown; the words are the reader's (`safeError`). */
class AgentUnavailableException(val agent: String, val reason: String) : Exception("Agent unavailable: $reason") {
    companion object {
        const val NotInstalled = "not_installed"
        const val AdapterMissing = "adapter_missing"
        const val StartFailed = "start_failed"
        const val NotStarted = "not_started"
        /** Its Host runs, and nobody is signed in to the agent on the computer: nothing can be begun until someone is. */
        const val AuthRequired = "auth_required"
        /** The computer's own refusal of a start; any other failure is said as it always was. */
        fun from(agent: String, refused: dev.codexpocket.wire.WireException): AgentUnavailableException? = when (refused.code) {
            "agent_not_installed" -> NotInstalled
            "agent_adapter_missing" -> AdapterMissing
            "agent_start_failed" -> StartFailed
            "agent_auth_required" -> AuthRequired
            else -> null
        }?.let { AgentUnavailableException(agent, it) }
    }
}
