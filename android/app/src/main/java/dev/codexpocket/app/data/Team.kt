package dev.codexpocket.app.data

import kotlinx.serialization.json.*

/** The computer keeps teams in conversations (`team/list`, `team/save`, `team/send`, `team/stop`, `team/changed`). */
const val TeamCapability = "team.v1"
/** The computer also keeps a team's rules and what was not started, tells what each member is at, and takes more from a phone (`team/retry`, `team/unqueue`, `team/reset`, `team/held`). */
const val TeamOpsCapability = "team.v2"
/** The member's own catalog, and per-turn model selection even in a conversation already begun. */
const val TeamModelsCapability = "team/models"
/**
 * The lead also sums up what the reader asked of members directly and is told whom the reader stopped; it proposes
 * members (`proposed`, `team/proposal`), and what it asks again of a member the reader stopped is held (`stopped`).
 */
const val TeamProposalsCapability = "team.v3"
const val TeamChanged = "team/changed"
const val TeamTemplatesChanged = "team/templates/changed"

/**
 * A part in a team: what it is called, the agent that plays it, and what it is to do. The name is what stands after
 * an `@`, so it is one word with nothing in it that would end an address.
 */
data class TeamRole(val name: String, val agent: String = CodexAgent, val model: String? = null, val brief: String = "") {
    fun json() = buildJsonObject { put("name", name.trim()); put("agent", agent); model?.takeIf(String::isNotBlank)?.let { put("model", it) }; put("brief", brief.trim()) }
    companion object {
        const val NameLimit = 24
        const val BriefLimit = 2000
        private const val Barred = "@`\"'<>,，、：:;；()（）[]"
        fun from(raw: JsonElement?): TeamRole? {
            val o = raw as? JsonObject ?: return null
            val name = o.string("name").takeIf(String::isNotBlank) ?: return null
            return TeamRole(name, o.string("agent").ifBlank { CodexAgent }, o.string("model").takeIf(String::isNotBlank), o.string("brief"))
        }
        /** Whether [name] can be a member's: the computer refuses any other, so it is said before it is asked. */
        fun validName(name: String): Boolean {
            val said = name.trim()
            return said.isNotEmpty() && said.codePointCount(0, said.length) <= NameLimit && said.none { it.isWhitespace() || it.isISOControl() || it in Barred } &&
                !said.equals("lead", ignoreCase = true) && !said.equals("user", ignoreCase = true)
        }
    }
}

/**
 * How far a team works by itself: whether the lead may start members ([delegate]), whether members may start one
 * another ([relay]), how many steps deep work is passed on from one thing the reader said ([depth]), and whether the
 * lead is given a turn to conclude once the members it started have finished ([conclude]).
 */
data class TeamRules(val delegate: Boolean = true, val relay: Boolean = true, val conclude: Boolean = true, val depth: Int = 2) {
    fun json() = buildJsonObject { put("delegate", delegate); put("relay", relay); put("conclude", conclude); put("depth", depth.coerceIn(1, 3)) }
    companion object {
        fun from(raw: JsonElement?): TeamRules {
            val o = raw as? JsonObject ?: return TeamRules()
            fun flag(name: String) = (o[name] as? JsonPrimitive)?.booleanOrNull ?: true
            return TeamRules(flag("delegate"), flag("relay"), flag("conclude"), ((o["depth"] as? JsonPrimitive)?.intOrNull ?: 2).coerceIn(1, 3))
        }
    }
}

/** What a member was last started with: who asked (`user`, `lead`, a member), the words, and whether it is a review. */
data class TeamAsked(val id: String, val by: String, val text: String, val at: Long, val intent: String? = null, val chain: String = "") {
    val review get() = intent == "review"
    companion object {
        fun from(raw: JsonElement?): TeamAsked? {
            val o = raw as? JsonObject ?: return null
            return TeamAsked(o.string("id"), o.string("by").ifBlank { "user" }, o.string("text"), o.number("at"), o.string("intent").takeIf(String::isNotBlank), o.string("chain"))
        }
    }
}

/** A member's last answer, in brief. */
data class TeamSaid(val text: String, val at: Long)

/** Something asked of a member that waits for it to be free. */
data class TeamQueued(val id: String, val by: String, val text: String)

/** How much the computer keeps waiting for one member at work. More from the reader is refused (`team_queue_full`). */
const val TeamQueueLimit = 4

/**
 * Something one of the team asked of a member that was not started: work had been passed on far enough
 * (`chain_limit`), the team's rules say the lead (`delegate_off`) or members (`relay_off`) start nobody by themselves,
 * the member already had as much waiting as it can take (`queue_full`), the member could not be started or was still
 * waiting when the helper restarted (`start_failed`), or the lead, summing up, asked again a member the reader had
 * stopped (`stopped`).
 */
data class TeamHeld(val id: String, val by: String, val to: String, val text: String, val reason: String)

/**
 * A member the team's lead would have join, and what it would ask of it first ([task]): the reader's to let join, as
 * it is or changed, or to turn down. Only one whose agent is on the computer is told of.
 */
data class TeamProposal(val id: String, val name: String, val agent: String, val agentName: String, val model: String?, val brief: String, val task: String?) {
    val role get() = TeamRole(name, agent, model, brief)
    companion object {
        fun from(raw: JsonElement?): TeamProposal? {
            val o = raw as? JsonObject ?: return null
            val id = o.string("id").takeIf(String::isNotBlank) ?: return null
            val name = o.string("name").takeIf(String::isNotBlank) ?: return null
            val agent = o.string("agent").ifBlank { CodexAgent }
            return TeamProposal(id, name, agent, o.string("agentName").ifBlank { agentDisplayName(agent) }, o.string("model").takeIf(String::isNotBlank), o.string("brief"),
                o.string("task").takeIf(String::isNotBlank))
        }
    }
}

/**
 * One member of a conversation's team, as the computer keeps it. Its own conversation ([store], [thread]) is begun the
 * first time it is addressed; [status] is `idle`, `starting`, `running`, `waiting` (on the reader) or `failed`, with
 * [error] saying why it could not be started; [waiting] is how many things asked of it wait for it to be free.
 */
data class TeamMember(val name: String, val agent: String, val agentName: String, val model: String?, val brief: String, val store: String, val thread: String,
    val status: String, val turn: String?, val error: String?, val waiting: Int,
    /** What it is at, or was last: told by a computer that tells it, else unknown. */
    val asked: TeamAsked? = null, val said: TeamSaid? = null, val queued: List<TeamQueued> = emptyList(), val startedAt: Long? = null, val turns: Int = 0) {
    val begun get() = thread.isNotEmpty() && store.isNotEmpty()
    val busy get() = status in setOf("starting", "running", "waiting")
    val role get() = TeamRole(name, agent, model, brief)
    /** Whether its name or its part says it is there to review what others did. */
    val reviews get() = listOf(name, brief.lineSequence().firstOrNull().orEmpty()).any { said -> ReviewWords.any { said.contains(it, ignoreCase = true) } }
    fun key(computerId: String) = ThreadKey(computerId, store, thread)
    companion object {
        fun from(raw: JsonElement?): TeamMember? {
            val o = raw as? JsonObject ?: return null
            val name = o.string("name").takeIf(String::isNotBlank) ?: return null
            val agent = o.string("agent").ifBlank { CodexAgent }
            return TeamMember(name, agent, o.string("agentName").ifBlank { agentDisplayName(agent) }, o.string("model").takeIf(String::isNotBlank), o.string("brief"),
                o.string("store"), o.string("thread"), o.string("status", "idle"), o.string("turn").takeIf(String::isNotBlank), o.string("error").takeIf(String::isNotBlank),
                (o["waiting"] as? JsonPrimitive)?.intOrNull ?: 0, TeamAsked.from(o["asked"]),
                (o["said"] as? JsonObject)?.let { said -> TeamSaid(said.string("text"), said.number("at")) }?.takeIf { it.text.isNotBlank() },
                (o["queued"] as? JsonArray).orEmpty().mapNotNull { row -> (row as? JsonObject)?.let { TeamQueued(it.string("id"), it.string("by").ifBlank { "user" }, it.string("text")) } },
                o.number("startedAt").takeIf { it > 0 }, (o["turns"] as? JsonPrimitive)?.intOrNull ?: 0)
        }
    }
}

/**
 * A conversation with a team in it: the conversation itself, whose agent leads, and its members. [notice] is
 * `chain_limit` when members were not started because work had been passed on far enough without the reader.
 */
data class TeamRoom(val id: String, val leadStore: String, val leadThread: String, val leadAgent: String, val leadName: String, val cwd: String, val title: String,
    val members: List<TeamMember>, val notice: String? = null, val updatedAt: Long = 0, val rules: TeamRules = TeamRules(), val held: List<TeamHeld> = emptyList(),
    val proposed: List<TeamProposal> = emptyList()) {
    fun leads(chat: ChatEntity?) = chat != null && chat.key.nativeId == leadThread && chat.key.configStoreId == leadStore
    fun member(name: String) = members.firstOrNull { it.name == name }
    val working get() = members.filter { it.busy }
    /**
     * The members a review would be asked of, likeliest first: the ones whose name or part says they review, then the
     * rest. Never one of [of], whose own work it is.
     */
    fun reviewers(of: Collection<String> = emptyList()): List<TeamMember> = members.filterNot { it.name in of }.sortedByDescending { it.reviews }
    companion object {
        fun from(raw: JsonElement?): TeamRoom? {
            val o = raw as? JsonObject ?: return null
            val id = o.string("id").takeIf(String::isNotBlank) ?: return null
            val lead = o.obj("lead")
            val agent = lead.string("agent").ifBlank { CodexAgent }
            return TeamRoom(id, lead.string("store"), lead.string("thread"), agent, lead.string("name").ifBlank { agentDisplayName(agent) }, o.string("cwd"), o.string("title"),
                (o["members"] as? JsonArray).orEmpty().mapNotNull(TeamMember::from).distinctBy { it.name }, o.string("notice").takeIf(String::isNotBlank), o.number("updatedAt"),
                TeamRules.from(o["rules"]), (o["held"] as? JsonArray).orEmpty().mapNotNull { row ->
                    (row as? JsonObject)?.let { TeamHeld(it.string("id"), it.string("by"), it.string("to"), it.string("text"), it.string("reason")) }?.takeIf { it.id.isNotBlank() && it.to.isNotBlank() }
                }, (o["proposed"] as? JsonArray).orEmpty().mapNotNull(TeamProposal::from).distinctBy { it.id })
        }
        fun list(raw: JsonElement?): List<TeamRoom> = (raw as? JsonArray).orEmpty().mapNotNull(::from).distinctBy { it.id }
    }
}

/** A team kept to be used again, for any project or for the one at [cwd]. */
data class TeamTemplate(val id: String, val name: String, val cwd: String?, val roles: List<TeamRole>) {
    companion object {
        fun list(raw: JsonElement?): List<TeamTemplate> = (raw as? JsonArray).orEmpty().mapNotNull { row ->
            val o = row as? JsonObject ?: return@mapNotNull null
            val id = o.string("id").takeIf(String::isNotBlank) ?: return@mapNotNull null
            TeamTemplate(id, o.string("name"), o.string("cwd").takeIf(String::isNotBlank), (o["roles"] as? JsonArray).orEmpty().mapNotNull(TeamRole::from))
        }
    }
}

/** These with the room the computer just told of: as it now stands, or gone where its conversation has no team any more. */
internal fun List<TeamRoom>.holding(raw: JsonElement?): List<TeamRoom> {
    val o = raw as? JsonObject ?: return this
    val id = o.string("id")
    if ((o["removed"] as? JsonPrimitive)?.booleanOrNull == true) return filterNot { it.id == id }
    val room = TeamRoom.from(o) ?: return this
    return if (any { it.id == room.id }) map { if (it.id == room.id) room else it } else this + room
}

private val ReviewWords = listOf("评审", "审阅", "审查", "review")

/** Whether conversations can have teams: the computer keeps them, and tells this phone of other agents. */
val PocketState.teams get() = TeamCapability in capabilities && hostsAgents

/** Whether the computer keeps a team's rules and takes the rest of what a phone can ask about a member. */
val PocketState.teamOps get() = teams && TeamOpsCapability in capabilities

/** Whether the lead sums up all the members' work by itself, is told of whom the reader stopped, and proposes members. */
val PocketState.teamProposals get() = teamOps && TeamProposalsCapability in capabilities

/** The team in [chat], where it has one. */
fun PocketState.teamFor(chat: ChatEntity? = selected): TeamRoom? = chat?.let { open -> teamRooms.firstOrNull { it.leads(open) } }

/** The members' own conversations. They are read in the conversation they are members of, and listed nowhere else. */
fun PocketState.teamMemberKeys(): Set<ThreadKey> {
    val computer = computerId ?: return emptySet()
    return teamRooms.flatMap { room -> room.members.filter { it.begun }.map { it.key(computer) } }.toSet()
}

/** The team that the conversation [member] is a member's own in, if it is one. */
fun PocketState.teamOf(member: ThreadKey): TeamRoom? = teamRooms.firstOrNull { room -> room.members.any { it.begun && it.key(member.computerId) == member } }

/**
 * What a member's own conversation is called where it is opened alone: the member, and the conversation it is a member
 * of. Its own title is whatever its agent made of the first thing it was told, which is Pocket's words and not a name.
 */
fun PocketState.memberTitle(chat: ChatEntity? = selected): String? {
    val own = chat ?: return null
    val room = teamOf(own.key) ?: return null
    val member = room.members.firstOrNull { it.begun && it.key(own.key.computerId) == own.key } ?: return null
    return listOf(member.name, room.title).filter(String::isNotBlank).joinToString(" · ")
}

/**
 * A conversation's title as it is shown. Codex titles a conversation nobody named by the first thing said in it, and
 * where that began with what Pocket put ahead of the reader's words (a team's lead told of its members) it is no name.
 */
fun String.shownTitle(): String = if (trimStart().startsWith(PocketContext.OPEN)) "" else this

/** The conversations a list shows: all but the members' own. */
fun PocketState.listedChats(): List<ChatEntity> = teamMemberKeys().let { members -> if (members.isEmpty()) chats else chats.filterNot { it.key in members } }

/**
 * Whether a team can be put in [chat] or changed there now: the computer keeps teams, it is reached, the conversation
 * is an ordinary one of its own (not a member's, not a subagent's), and where it runs is reached too.
 */
fun PocketState.canTeam(chat: ChatEntity? = selected): Boolean {
    if (chat == null || !teams || !online || chat.archived || chat.isSubagent || teamPending || chat.key in teamMemberKeys()) return false
    return runtimes.any { it.online && (it.id == chat.runtimeId || chat.isCodex && it.isCodex && chat.runtimeId == "history:${it.configStoreId}") }
}

/**
 * What the reader says to members, on its way: shown at once, until the members' own conversations tell of it.
 * [failed] once the computer has answered and none of the members it was for could be started: no conversation will
 * ever tell of it, so it stays, saying so, until it is said again or taken away.
 */
data class TeamOutgoing(val id: String, val lead: ThreadKey, val text: String, val at: Long, val members: List<String>, val dispatch: String? = null,
    val failed: Boolean = false,
    /** How many turns of each member had ended when the computer answered: one more says a turn ran since. */
    val turns: Map<String, Int> = emptyMap(),
    /** The members the page chose rather than the words, and what the page asked of them: said again as they were on a retry. */
    val to: List<String> = emptyList(), val intent: String? = null, val of: List<String> = emptyList())

/**
 * Whether what the reader said to members is still on its way: some member it was for has it waiting, is at work on it,
 * or has had a turn end since (which tells of it, or will once read). Stopped before any turn of it, or taken out of
 * what waits, it never will be, and it would say "正在叫" until it was too old to keep. Only a `team.v2` computer says
 * what a member was asked and what waits for it; with an older one it stays as before.
 */
internal fun PocketState.teamOnItsWay(sent: TeamOutgoing): Boolean {
    val dispatch = sent.dispatch ?: return true
    if (!teamOps) return true
    val room = teamRooms.firstOrNull { it.leadStore == sent.lead.configStoreId && it.leadThread == sent.lead.nativeId } ?: return true
    return sent.members.any { name ->
        val member = room.member(name) ?: return@any false
        member.queued.any { it.id == dispatch } || (member.asked?.id == dispatch && (member.busy || member.turns > (sent.turns[name] ?: -1)))
    }
}

object TeamMentions {
    /**
     * The members a reader's message addresses with an `@`, in the order it names them: anywhere in it but inside code,
     * where the `@` does not follow a letter or digit (an address is not a part of another word). The computer reads a
     * message the same way; this only decides which way the message goes.
     */
    fun addressed(text: String, names: List<String>): List<String> {
        val ordered = names.sortedByDescending { it.codePointCount(0, it.length) }
        val found = mutableListOf<String>()
        var fenced = false
        text.lineSequence().forEach { line ->
            val trimmed = line.trimStart()
            if (trimmed.startsWith("```") || trimmed.startsWith("~~~")) fenced = !fenced
            if (fenced) return@forEach
            var code = false
            var before = ' '
            line.forEachIndexed { index, c ->
                if (c == '`') code = !code
                else if (c == '@' && !code && !(before.isAsciiLetterOrDigit() || before in "._-/\\")) {
                    val rest = line.substring(index + 1)
                    ordered.firstOrNull { name ->
                        val next = rest.getOrNull(name.length)
                        rest.startsWith(name, ignoreCase = true) && !(name.last().isAsciiLetterOrDigit() && next != null && (next.isAsciiLetterOrDigit() || next == '_' || next == '-'))
                    }?.let { if (it !in found) found += it }
                }
                before = c
            }
        }
        return found
    }
    private fun Char.isAsciiLetterOrDigit() = this in 'a'..'z' || this in 'A'..'Z' || this in '0'..'9'
    /** [text] with every member's address taken out, for where the words are shown beside who they were for. */
    fun without(text: String, names: List<String>): String {
        var said = text
        names.sortedByDescending { it.length }.forEach { name -> said = said.replace(Regex("(?i)(^|(?<![A-Za-z0-9._/\\\\-]))@" + Regex.escape(name) + "[ \\t]?"), "") }
        return said.trim()
    }
}

/** A part a team often has, to begin a member from. What it says of the part is the reader's to change. */
data class TeamPreset(val name: String, val brief: String)

val TeamPresets = listOf(
    TeamPreset("前端", "负责界面与交互：页面、组件、样式和前端状态。不改后端接口的实现；需要接口变动时说清楚要什么。"),
    TeamPreset("后端", "负责服务端：接口、数据模型、业务逻辑和它们的测试。不改界面代码；接口有变化时说明字段和用法。"),
    TeamPreset("测试", "负责验证：补测试、跑测试、复现问题并说明结论。发现问题时指出位置和原因，不替别人大改实现。"),
    TeamPreset("评审", "负责审阅改动：找出错误、风险和遗漏，按严重程度列出。只读代码和运行检查，不直接修改。"),
)

/** What a member's turn was begun with, read out of what Pocket put ahead of it. */
data class TeamAsk(val dispatch: String, val by: String, val member: String, val text: String,
    /** All that came of one thing said is one chain; [depth] is how many times it had been passed on when this was asked. */
    val chain: String = "", val depth: Int = 0, val intent: String? = null, val of: List<String> = emptyList()) {
    val byReader get() = by == "user"
    val review get() = intent == "review"
    companion object {
        fun of(context: PocketContext?, text: String): TeamAsk? = context?.takeIf { it.team && it.member.isNotBlank() }?.let {
            TeamAsk(it.dispatch, it.by.ifBlank { "user" }, it.member, text, it.chain, it.depth, it.intent.takeIf(String::isNotBlank), it.of.split(',').map(String::trim).filter(String::isNotBlank))
        }
    }
}

/**
 * What a review came to, read from the answer of the member that was asked for it: whether anything must be fixed,
 * and how many findings it lists. An answer that says neither is no review.
 */
data class TeamVerdict(val pass: Boolean?, val findings: Int) {
    companion object {
        private val line = Regex("""(?m)^ {0,3}::review\{\s*verdict\s*=\s*"(pass|changes)"\s*\}[ \t]*$""")
        private val fenceMarker = Regex("^(`{3,}|~{3,})")
        /** [text] without what stands inside code fences: a verdict quoted there as an example says nothing of the review. */
        private fun outsideCode(text: String): String {
            var fence: String? = null
            val kept = StringBuilder()
            for (row in text.lineSequence()) {
                val marker = fenceMarker.find(row.trimStart())?.value
                val open = fence
                when {
                    marker != null -> fence = if (open == null) marker else if (marker.startsWith(open)) null else open
                    open == null -> kept.append(row)
                }
                kept.append('\n')
            }
            return kept.toString()
        }
        fun of(text: String): TeamVerdict? {
            val said = line.findAll(outsideCode(text)).lastOrNull()?.groupValues?.get(1)
            val findings = CodeComments.split(text)?.sumOf { (it as? CodeCommentPart.Group)?.comments?.size ?: 0 } ?: 0
            return if (said == null && findings == 0) null else TeamVerdict(said?.let { it == "pass" }, findings)
        }
    }
}
