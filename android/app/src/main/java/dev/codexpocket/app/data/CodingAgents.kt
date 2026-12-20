package dev.codexpocket.app.data

import kotlinx.serialization.json.*

/** Said by a helper that hosts other coding agents, and by this phone in its hello: one that does not is told of none. */
const val AgentsCapability = "agents.v1"
/** The agent of a runtime or a conversation that names none. */
const val CodexAgent = "codex"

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

/** Another agent that could not take a conversation. [agent] is its name as shown; the words are the reader's (`safeError`). */
class AgentUnavailableException(val agent: String, val reason: String) : Exception("Agent unavailable: $reason") {
    companion object {
        const val NotInstalled = "not_installed"
        const val AdapterMissing = "adapter_missing"
        const val StartFailed = "start_failed"
        const val NotStarted = "not_started"
        /** The computer's own refusal of a start; any other failure is said as it always was. */
        fun from(agent: String, refused: dev.codexpocket.wire.WireException): AgentUnavailableException? = when (refused.code) {
            "agent_not_installed" -> NotInstalled
            "agent_adapter_missing" -> AdapterMissing
            "agent_start_failed" -> StartFailed
            else -> null
        }?.let { AgentUnavailableException(agent, it) }
    }
}
