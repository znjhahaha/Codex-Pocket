package dev.codexpocket.app.data

import kotlinx.serialization.json.*

internal enum class ComposerTriggerKind { Command, Reference }
internal data class ComposerTriggerRange(val start: Int, val end: Int)

/** UTF-16 offsets, like TextFieldValue. The snapshot also lets the parent reject stale queries. */
internal data class ComposerTrigger(
    val kind: ComposerTriggerKind,
    val query: String,
    val range: ComposerTriggerRange,
    val cursor: Int,
    val draft: String,
)

internal data class ComposerReplacement(val text: String, val cursor: Int)

/** Only the collapsed caret's token is active; the suffix of that token is replaced as well. */
internal fun composerTrigger(text: String, selectionStart: Int, selectionEnd: Int = selectionStart): ComposerTrigger? {
    if (selectionStart != selectionEnd || selectionStart !in 1..text.length) return null
    val cursor = selectionStart
    var start = cursor - 1
    while (start > 0 && !composerTokenBoundary(text[start - 1])) start--
    val kind = when (text[start]) {
        '/' -> if (start == 0) ComposerTriggerKind.Command else return null
        '@' -> if (start == 0 || text[start - 1].isWhitespace() || text[start - 1] in "([{"
        ) ComposerTriggerKind.Reference else return null
        else -> return null
    }
    var end = cursor
    while (end < text.length && !composerTokenBoundary(text[end])) end++
    val token = text.substring(start + 1, end)
    // An agent names its commands itself: some carry a colon or a dot (a plugin's, a server's).
    if ('@' in token || '$' in token || (kind == ComposerTriggerKind.Command &&
            token.any { !it.isLetterOrDigit() && it !in "-_:." })) return null
    if (composerInCode(text, start)) return null
    return ComposerTrigger(kind, text.substring(start + 1, cursor), ComposerTriggerRange(start, end), cursor, text)
}

private fun composerTokenBoundary(char: Char) = char.isWhitespace() || char in "([{)]},;!?<>\"'`"

/** Markdown fences accept up to three leading spaces and require a matching closing fence. */
private fun composerInCode(text: String, offset: Int): Boolean {
    var fence: Char? = null
    var fenceLength = 0
    var inlineTicks = 0
    var lineStart = 0
    while (lineStart <= offset) {
        val lineEnd = text.indexOf('\n', lineStart).let { if (it < 0) text.length else it }
        var content = lineStart
        while (content < lineEnd && text[content] == ' ') content++
        var ticksEnd = content
        if (content < lineEnd && text[content] in "`~") {
            while (ticksEnd < lineEnd && text[ticksEnd] == text[content]) ticksEnd++
        }
        val count = ticksEnd - content
        val marker = text.getOrNull(content)
        val closing = fence != null && marker == fence && count >= fenceLength &&
            text.substring(ticksEnd, lineEnd).isBlank()
        val opening = fence == null && count >= 3 && content - lineStart <= 3 &&
            (marker != '`' || '`' !in text.substring(ticksEnd, lineEnd))
        if (closing && content - lineStart <= 3) {
            fence = null; inlineTicks = 0
        } else if (opening) {
            fence = marker; fenceLength = count; inlineTicks = 0
        } else if (fence == null) {
            var index = lineStart
            while (index < minOf(lineEnd, offset)) {
                if (text[index] == '\\') { index += 2; continue }
                if (text[index] != '`') { index++; continue }
                val tickStart = index
                while (index < lineEnd && text[index] == '`') index++
                val run = index - tickStart
                if (inlineTicks == 0) inlineTicks = run else if (inlineTicks == run) inlineTicks = 0
            }
        }
        if (lineEnd >= offset) return fence != null || inlineTicks != 0
        lineStart = lineEnd + 1
    }
    return false
}

/** No send or action execution; surrounding text and punctuation survive verbatim. */
internal fun replaceComposerTrigger(text: String, trigger: ComposerTrigger, token: String): ComposerReplacement? {
    if (text != trigger.draft || composerTrigger(text, trigger.cursor) != trigger) return null
    val range = trigger.range
    return ComposerReplacement(text.replaceRange(range.start, range.end, token), range.start + token.length)
}

/** This is an allowlist of actions the Android parent can actually handle. None is offered by default. */
internal enum class ComposerAction(val command: String, val title: String, val detail: String, val aliases: String = "") {
    Plan("plan", "Plan", "切换规划模式"),
    Models("model", "模型", "选择模型和推理强度", "models"),
    Goal("goal", "目标", "设置当前对话目标"),
    Rename("rename", "重命名", "修改当前对话名称"),
    Compact("compact", "压缩上下文", "压缩当前对话上下文"),
    Files("mention", "文件引用", "选择工作区文件或原生引用", "files reference"),
}

internal enum class ComposerSuggestionGroup(val label: String) {
    /** [Agent] holds what another agent's session takes after a slash; it is headed by that agent's own name. */
    /** [Members] are those of the conversation's team: addressed, a member is who the message goes to. */
    Members("成员"), Commands("命令"), Agent("Agent 的命令"), Skills("技能"), Files("文件"), Plugins("插件"), Stash("灵感"),
}

/** [trigger] identifies the returned data, not just its query string. Parent owns runtime/generation guards. */
internal data class ComposerSuggestionsState(
    val trigger: ComposerTrigger? = null,
    val online: Boolean = false,
    val loading: Boolean = false,
    val data: List<JsonObject> = emptyList(),
    val error: String? = null,
    val unsupported: Set<String> = emptySet(),
    val actions: Set<ComposerAction> = emptySet(),
    /** The phone's own notes. They are matched here, not on the computer, which cannot read them. */
    val stash: List<StashNote> = emptyList(),
    /** Skills and plugin references are Codex's: what another agent lacks of them is not remarked on. */
    val codex: Boolean = true,
    /** What another agent's session takes after a slash, as that agent lists it. */
    val commands: List<AgentCommand> = emptyList(),
    /** Whose those are: the agent's id, for its mark, and the name it goes by. */
    val agent: String = "",
    val agentName: String = "",
    /** The members of the conversation's team, offered after an `@` ahead of anything else. */
    val members: List<TeamMember> = emptyList(),
)

internal data class ComposerSuggestion(
    val key: String,
    val group: ComposerSuggestionGroup,
    val title: String,
    val detail: String,
    val action: ComposerAction? = null,
    val reference: JsonObject? = null,
    val token: String? = null,
    /** Whose mark leads the row, where it is a member of a team. */
    val agent: String? = null,
)
internal data class ComposerSuggestionSection(val group: ComposerSuggestionGroup, val candidates: List<ComposerSuggestion>)

private fun JsonObject.referenceString(key: String) = (get(key) as? JsonPrimitive)?.takeIf { it.isString }?.content.orEmpty()

/** Use the repository's token rule. A raw plugin catalog entry has no mention proof. */
internal fun composerReferenceToken(value: JsonObject): String? {
    if (listOf("supported", "enabled", "installed").any { key ->
            key in value && (value[key] as? JsonPrimitive)?.booleanOrNull != true }) return null
    val name = value.referenceString("name")
    val path = value.referenceString("path")
    if (path.isBlank() || path.any { it.isISOControl() } || name.any { it.isISOControl() }) return null
    val token = referenceToken(value) ?: return null
    if ("token" in value && value.referenceString("token") != token) return null
    return token
}

/** Queries never select a candidate or run commands. Only current, verified results become rows. */
internal fun composerSuggestionGroups(trigger: ComposerTrigger, state: ComposerSuggestionsState): List<ComposerSuggestionSection> {
    if (!state.online) return emptyList()
    val candidates = mutableListOf<ComposerSuggestion>()
    val query = trigger.query
    if (trigger.kind == ComposerTriggerKind.Command) {
        ComposerAction.entries.filter { it in state.actions &&
            listOf(it.command, it.title, it.aliases).any { text -> text.contains(query, ignoreCase = true) } }
            .forEach { candidates += ComposerSuggestion("command:${it.command}", ComposerSuggestionGroup.Commands,
                "/${it.command}", "${it.title} · ${it.detail}", action = it) }
        // The agent's own commands are written into the message and sent as the reader sends anything; one that Pocket
        // does itself under the same name (compacting) is offered once, as Pocket's. An agent may list a hundred (its
        // skills are commands too): those whose name begins with what was typed come first, then those whose name
        // holds it, then those only found by what they do, each in the agent's own order.
        val taken = ComposerAction.entries.filter { it in state.actions }.map { it.command }.toSet()
        fun rank(command: AgentCommand) = when {
            command.name.startsWith(query, ignoreCase = true) -> 0
            command.name.contains(query, ignoreCase = true) -> 1
            command.description.contains(query, ignoreCase = true) -> 2
            else -> null
        }
        state.commands.filter { it.name !in taken }.mapNotNull { command -> rank(command)?.let { it to command } }.sortedBy { it.first }
            .forEach { (_, it) -> candidates += ComposerSuggestion("agent-command:${it.name}", ComposerSuggestionGroup.Agent, "/${it.name}",
                listOfNotNull(it.description.takeIf(String::isNotBlank), it.hint).joinToString(" · "), token = "/${it.name}") }
    }
    if (trigger.kind == ComposerTriggerKind.Reference) {
        // A member's name is written into the message as it stands: the computer reads whom a message addresses.
        state.members.filter { query.isBlank() || it.name.contains(query, ignoreCase = true) }.sortedBy { !it.name.startsWith(query, ignoreCase = true) }
            .forEach { member -> candidates += ComposerSuggestion("member:${member.name}", ComposerSuggestionGroup.Members, "@${member.name}",
                listOf(member.agentName, member.brief.lineSequence().firstOrNull().orEmpty()).filter(String::isNotBlank).joinToString(" · "), token = "@${member.name}", agent = member.agent) }
        state.stash.filter { note -> note.status != StashStatus.Done && (query.isBlank() || note.id.toString() == query.removePrefix("#") ||
            note.displayTitle.contains(query, ignoreCase = true) || note.body.contains(query, ignoreCase = true)) }
            .sortedByDescending { it.updated }.take(6)
            .forEach { note -> candidates += ComposerSuggestion("stash:${note.id}", ComposerSuggestionGroup.Stash, "#${note.id} ${note.displayTitle}",
                "${note.status.label} · 内容会随消息一起发出", token = StashText.reference(note)) }
    }
    if (state.trigger == trigger && !state.loading && state.error == null) {
        state.data.forEach { value ->
            val token = composerReferenceToken(value) ?: return@forEach
            val group = when (value.referenceString("type")) {
                "skill" -> ComposerSuggestionGroup.Skills
                "file", "directory" -> ComposerSuggestionGroup.Files
                "mention" -> ComposerSuggestionGroup.Plugins
                else -> return@forEach
            }
            if (trigger.kind == ComposerTriggerKind.Command && group != ComposerSuggestionGroup.Skills) return@forEach
            val name = value.referenceString("name").ifBlank { value.referenceString("path") }
            val path = value.referenceString("path")
            if (!name.contains(query, ignoreCase = true) && !path.contains(query, ignoreCase = true)) return@forEach
            val detail = value.referenceString("description").takeIf(String::isNotBlank) ?: path
            candidates += ComposerSuggestion("${group.name}:$path:$name", group, name, detail, reference = value, token = token)
        }
    }
    return ComposerSuggestionGroup.entries.mapNotNull { group ->
        candidates.filter { it.group == group }.distinctBy { it.key }.takeIf { it.isNotEmpty() }
            ?.let { ComposerSuggestionSection(group, it) }
    }
}
