package dev.codexpocket.app.ui

import dev.codexpocket.app.data.*
import java.util.Locale

/**
 * Exact native paths: a similar-looking path on another computer is another project. One folder is one project however
 * its path is spelled, though: [cwd] is the spelling it was first met in, and what makes two the same is [folder].
 */
internal data class HomeProject(val computerId: String, val cwd: String) {
    val folder: String = homeFolder(cwd)
    val id: String get() = homeScopeKey(computerId, folder)
    val title: String get() = projectName(cwd).ifBlank { "无项目" }
    override fun equals(other: Any?) = other is HomeProject && computerId == other.computerId && folder == other.folder
    override fun hashCode() = 31 * computerId.hashCode() + folder.hashCode()
}

/**
 * The folder [cwd] names, spelled one way. Agents write the same Windows folder differently: Codex as Windows gives a
 * path's full name (`\\?\D:\work\shop`), another agent as it was given it (`D:/work/shop`), and conversations of both in
 * one folder are one project. Only that is made alike, the prefix and the slashes of a path on a drive: its case is
 * its own, and any other path (a share, a path of another system) is left as it is.
 */
internal fun homeFolder(cwd: String): String {
    val path = if (cwd.startsWith("\\\\?\\") && cwd.length >= 7 && cwd[4].isLetter() && cwd[5] == ':') cwd.substring(4) else cwd
    if (path.length < 3 || path[1] != ':' || !path[0].isLetter() || (path[2] != '/' && path[2] != '\\')) return cwd
    val native = path.replace('/', '\\').trimEnd('\\')
    return if (native.length == 2) native + '\\' else native
}

/**
 * A section of the home list. [initial] is how many of its conversations are on the page before more are asked for
 * (0: all of them), [step] how many each asking adds; [folded] is a section that starts closed, and [latest] the time
 * of its newest conversation, said on the header while it is closed.
 */
internal data class HomeChatGroup(val id: String, val title: String, val chats: List<ChatEntity>, val subtitle: String? = null,
    val initial: Int = 0, val step: Int = HomeOverviewStep, val folded: Boolean = false, val latest: Long = 0)

/** On the page of all projects a project shows its newest few; the rest are one tap away. */
internal const val HomeOverviewInitial = 3
internal const val HomeOverviewStep = 10
internal const val HomePinnedInitial = 5
/** One project's own page shows more of it at once. */
internal const val HomeProjectInitial = 12
internal const val HomeProjectStep = 20
/** Projects that start open on the page of all projects: the newest few, and any worked in within a week, up to a limit. */
internal const val HomeOpenProjects = 3
internal const val HomeOpenProjectsMost = 6
internal const val HomeFreshProjectMillis = 7 * 86_400_000L

internal fun homeScopeKey(computerId: String, runtimeOrPath: String?): String =
    "${computerId.length}:$computerId" + (runtimeOrPath?.let { "${it.length}:$it" } ?: "-")

private fun homeOrderedChats(chats: List<ChatEntity>): List<ChatEntity> = chats
    .sortedWith(compareByDescending<ChatEntity> { homeUpdatedAtMillis(it.updatedAt) }.thenBy { it.key.encoded }.thenBy { it.runtimeId }.thenBy { it.title })
    .distinctBy { it.key.encoded }

internal fun homeProjects(chats: List<ChatEntity>, computerId: String, runtimeFilter: String?, selected: HomeProject?): List<HomeProject> {
    val projects = homeOrderedChats(chats.filter {
        (computerId.isBlank() || it.key.computerId == computerId) && (runtimeFilter == null || it.runtimeId == runtimeFilter)
    }).map { HomeProject(it.key.computerId, it.cwd) }.distinct()
    return if (selected != null && selected !in projects) listOf(selected) + projects else projects
}

/** The agents whose conversations on this computer are in [chats], Codex first, then the others by how many they have. */
internal fun homeAgents(chats: List<ChatEntity>, computerId: String): List<String> =
    chats.filter { computerId.isBlank() || it.key.computerId == computerId }.groupingBy { it.agent }.eachCount().entries
        .sortedWith(compareByDescending<Map.Entry<String, Int>> { it.key == CodexAgent }.thenByDescending { it.value }.thenBy { it.key }).map { it.key }

internal fun homeFilteredChats(chats: List<ChatEntity>, computerId: String, runtimeFilter: String?, project: HomeProject?, search: String, archived: Boolean): List<ChatEntity> {
    val query = search.trim()
    return homeOrderedChats(chats.filter {
        (computerId.isBlank() || it.key.computerId == computerId) &&
            (runtimeFilter == null || it.runtimeId == runtimeFilter) && it.archived == archived &&
            (project == null || (it.key.computerId == project.computerId && homeFolder(it.cwd) == project.folder)) &&
            (query.isEmpty() || it.title.contains(query, true) || it.cwd.contains(query, true) || homeSafePreview(it.preview).contains(query, true))
    })
}

internal fun homeProjectGroups(chats: List<ChatEntity>): List<HomeChatGroup> = homeOrderedChats(chats)
    .groupBy { HomeProject(it.key.computerId, it.cwd) }
    .map { (project, rows) -> HomeChatGroup("project:${project.id}", project.title, rows, project.cwd.takeIf(String::isNotBlank)) }

/**
 * The page of all projects. What waits for an answer, what is running and what is pinned come first, each once and
 * out of its project (a project shows only its newest few, so a pin or a question would otherwise be out of sight);
 * then every project with its newest conversations. A project nothing has happened in for a while starts closed.
 */
internal fun homeOverviewGroups(chats: List<ChatEntity>, statuses: Map<String, String>, now: Long): List<HomeChatGroup> {
    val lifted = homeOrderedChats(chats).groupBy { chat ->
        when { statuses[chat.key.encoded] == "pending" -> "attention"; statuses[chat.key.encoded] == "inProgress" -> "running"; chat.pinned -> "pinned"; else -> "" }
    }
    val first = listOf(Triple("attention", "需要你处理", 0), Triple("running", "运行中", 0), Triple("pinned", "置顶", HomePinnedInitial)).mapNotNull { (id, title, initial) ->
        lifted[id]?.let { HomeChatGroup(id, title, it, initial = initial) }
    }
    var open = 0
    return first + homeProjectGroups(lifted[""].orEmpty()).mapIndexed { index, group ->
        val latest = homeUpdatedAtMillis(group.chats.first().updatedAt)
        val starts = index < HomeOpenProjects || (now - latest < HomeFreshProjectMillis && open < HomeOpenProjectsMost)
        if (starts) open++
        group.copy(initial = HomeOverviewInitial, folded = !starts, latest = latest)
    }
}

/** Selected projects partition into mutually exclusive sections; special views stay flat. */
internal fun homeChatGroups(chats: List<ChatEntity>, statuses: Map<String, String>, search: String, archived: Boolean): List<HomeChatGroup> {
    val ordered = homeOrderedChats(chats)
    if (search.isNotBlank() || archived) return listOf(HomeChatGroup(if (archived) "archive" else "search", if (archived) "已归档" else "搜索结果", ordered)).filter { it.chats.isNotEmpty() }
    val partitions = ordered.groupBy { chat ->
        when { statuses[chat.key.encoded] == "inProgress" -> "running"; chat.pinned -> "pinned"; else -> "recent" }
    }
    return listOf("running" to "运行中", "pinned" to "置顶", "recent" to "最近").mapNotNull { (id, title) ->
        partitions[id]?.let { HomeChatGroup(id, title, it, initial = if (id == "recent") HomeProjectInitial else 0, step = HomeProjectStep) }
    }
}

/** Whether a section is open: what was last chosen for it by hand, else how it starts. */
internal fun homeGroupOpen(group: HomeChatGroup, choices: List<String>): Boolean = when {
    "o:${group.id}" in choices -> true
    "c:${group.id}" in choices -> false
    else -> !group.folded
}

/** The choices after the section's header is tapped. A choice that only says how the section starts anyway is not kept. */
internal fun homeGroupToggled(group: HomeChatGroup, choices: List<String>): List<String> {
    val opens = !homeGroupOpen(group, choices)
    val rest = choices.filterNot { it == "o:${group.id}" || it == "c:${group.id}" }
    return if (opens == !group.folded) rest else rest + ((if (opens) "o:" else "c:") + group.id)
}

/** How many of a section's conversations are on the page: what was asked for, never less than it starts with or more than it has. */
internal fun homeGroupShown(group: HomeChatGroup, asked: Int?): Int =
    if (group.initial <= 0) group.chats.size else (asked ?: group.initial).coerceIn(group.initial.coerceAtMost(group.chats.size), group.chats.size)

// Cached previews have no trusted item type. Reject structured/control text rather than
// trying to extract a possibly private protocol field as a user-visible summary.
private val homeProtocolPreview = Regex(
    "(?im)(```|[<{]\\s*[/!]?\\s*(?:hook|system|developer|tool|function|environment_context|instructions|send_user_message_question_reply)|" +
        "(?:^|\\s)(?:hooks?/|hook(?:Prompt|Started|Completed|_prompt|_started|_completed)\\b|" +
        "(?:item|turn|thread)/(?:started|completed|updated|delta|error|failed)\\b)|" +
        "^\\s*(?:(?:SessionStart|UserPromptSubmit|PreToolUse|PostToolUse|SubagentStop)\\s*:|hooks?\\s*[:/]|hook\\s+(?:started|completed|prompt)\\b)|" +
        "[\"'](?:jsonrpc|method|params|tool_calls|hook_event_name)[\"']\\s*:)"
)

internal fun homeSafePreview(raw: String): String {
    // A conversation another one led to begins with what Pocket carried over; a preview cut off inside that says nothing.
    val said = dev.codexpocket.app.data.PocketContext.strip(raw.trim())
    if (said.startsWith(dev.codexpocket.app.data.PocketContext.OPEN)) return ""
    val text = homeUnwrapPreview(said)
    if (text.isEmpty() || text.length > 16_384 || text.startsWith('{') || text.startsWith('[') || homeProtocolPreview.containsMatchIn(text)) return ""
    return text.filter { !it.isISOControl() || it.isWhitespace() }.replace(Regex("\\s+"), " ").take(160)
}

/** Show the typed request, not Codex's attachment wrapper; a cut-off preview falls back to file names. */
internal fun homeUnwrapPreview(text: String): String {
    if (!text.startsWith("# Files mentioned by the user:")) return text
    val parsed = dev.codexpocket.app.data.UserMessageParsing.parse(text)
    if (parsed.request != text) return parsed.request
    // Collapsed single-line previews lose the newline before the request header.
    text.lastIndexOf("## My request:").takeIf { it >= 0 }?.let { return text.substring(it + 14).trim() }
    val names = Regex("(?:^|\\s)## ([^:\\n]+):").findAll(text).map { it.groupValues[1].trim() }.filter { it != "My request" }.toList()
    return names.joinToString("、")
}

/** Keep actionable signals visible offline; an acknowledged approval is no longer pending. */
internal fun homeChatStatus(s: PocketState, chat: ChatEntity): String {
    val questions = s.pendingQuestions[chat.key.encoded]
        ?: if (s.selected?.key == chat.key) s.advanced.asyncQuestions else emptyList()
    if (questions.any { !it.flag("submitted") } || s.approvals.any {
            it.runtimeId == chat.runtimeId && it.threadId == chat.key.nativeId && approvalNeedsAction(s, it)
        }) return "pending"
    if (s.commands.any { it.chatKey == chat.key && it.method != "approvals/respond" && CommandPolicy.blocksNewSend(it.status) }) return "unknown"
    val online = s.online && s.runtimes.any { it.id == chat.runtimeId && it.online }
    val nativeStatus = if (online && s.selected?.key == chat.key) {
        if (s.timeline.activeTurn != null) "inProgress" else s.timeline.status.ifBlank { chat.status }
    } else chat.status
    val normalized = when (nativeStatus.lowercase(Locale.ROOT)) {
        "inprogress", "in_progress", "running", "active" -> "inProgress"
        "pending", "waiting", "waitingonapproval", "waitingonuserinput" -> "pending"
        "failed", "systemerror" -> "failed"
        "completed", "interrupted", "unknown", "idle", "notloaded" -> nativeStatus.lowercase(Locale.ROOT)
        else -> "idle"
    }
    return when {
        online || normalized in setOf("failed", "pending", "unknown") -> normalized
        normalized == "inProgress" -> "lastRunning"
        else -> "offline"
    }
}

internal fun homeUpdatedAtMillis(value: Long): Long = when {
    value <= 0 -> 0
    value < 100_000_000_000L -> value * 1000
    else -> value
}
