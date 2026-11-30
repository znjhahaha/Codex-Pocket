package dev.codexpocket.app.data

import kotlinx.serialization.json.*

/** Progress of a note. It moves on by itself as the user acts on the note; the user can always set it back. */
enum class StashStatus(val wire: String, val label: String) {
    Collect("collect", "收集"), Ready("ready", "已成需求"), Doing("doing", "实施中"), Done("done", "已完成");
    companion object { fun of(value: String?) = entries.firstOrNull { it.wire == value } ?: Collect }
}

/** A conversation the note was sent to: the phone's encoded thread key plus what it looked like at the time. */
data class StashLink(val chat: String, val title: String, val project: String, val last: String, val at: Long) {
    fun json() = buildJsonObject { put("chat", chat); put("title", title); put("project", project); put("last", last); put("at", at) }
    companion object {
        fun from(value: JsonElement): StashLink? = (value as? JsonObject)?.let { o ->
            val chat = (o["chat"] as? JsonPrimitive)?.contentOrNull?.takeIf(String::isNotBlank) ?: return null
            StashLink(chat, o.text("title"), o.text("project"), o.text("last"), (o["at"] as? JsonPrimitive)?.longOrNull ?: 0)
        }
    }
}

data class StashNote(
    val id: Int,
    val title: String = "",
    val body: String = "",
    val status: StashStatus = StashStatus.Collect,
    val pinned: Boolean = false,
    val created: Long = 0,
    val updated: Long = 0,
    /** Bumped on every change to the text; an AI result computed from an older revision is never applied. */
    val revision: Long = 0,
    val project: String? = null,
    val sourceChat: String? = null,
    val sourceTitle: String? = null,
    val links: List<StashLink> = emptyList(),
    /** When the note as a whole is to be brought up again, in epoch milliseconds; a to-do carries its own time in its line. */
    val remind: Long? = null,
    /** Fields written by a later version are kept as they were. */
    val extra: Map<String, JsonElement> = emptyMap(),
) {
    val blank get() = title.isBlank() && body.isBlank()
    val displayTitle get() = title.ifBlank { StashText.firstLine(body) }.ifBlank { "无标题" }
    val marker get() = "[Stash #$id]"

    /**
     * The note with its to-do on [line] ticked or unticked. A note that is nothing but to-dos is finished with its
     * last one, and open again as soon as one of them is not done.
     */
    fun withTaskToggled(line: Int): StashNote {
        val changed = StashText.toggleTask(body, line)
        if (changed == body) return this
        val only = StashText.onlyTasks(changed)
        val open = StashText.tasks(changed).any { !it.done }
        return copy(body = changed, status = when {
            only && !open -> StashStatus.Done
            only && status == StashStatus.Done -> StashStatus.Collect
            else -> status
        })
    }
}

/** One `- [ ]` line of a note: where it is, what is to be done, and whether it has been. */
data class StashTask(val line: Int, val text: String, val done: Boolean, val due: java.time.LocalDateTime? = null)

private fun JsonObject.text(key: String) = (this[key] as? JsonPrimitive)?.contentOrNull.orEmpty()

/**
 * `N.md`: a front matter of `key: <one JSON value>` lines between `---` fences, then the Markdown body.
 * One value per line keeps the file readable and diffable while any text survives exactly.
 */
object StashFile {
    private val known = setOf("id", "title", "status", "pinned", "created", "updated", "revision", "project", "source", "links", "remind")

    fun encode(note: StashNote): String = buildString {
        append("---\n")
        line("id", JsonPrimitive(note.id))
        line("title", JsonPrimitive(note.title))
        line("status", JsonPrimitive(note.status.wire))
        line("pinned", JsonPrimitive(note.pinned))
        line("created", JsonPrimitive(note.created))
        line("updated", JsonPrimitive(note.updated))
        line("revision", JsonPrimitive(note.revision))
        note.project?.let { line("project", JsonPrimitive(it)) }
        if (note.sourceChat != null) line("source", buildJsonObject { put("chat", note.sourceChat); put("title", note.sourceTitle.orEmpty()) })
        if (note.links.isNotEmpty()) line("links", JsonArray(note.links.map(StashLink::json)))
        note.remind?.let { line("remind", JsonPrimitive(it)) }
        note.extra.toSortedMap().forEach { (key, value) -> line(key, value) }
        append("---\n")
        append(note.body)
    }

    private fun StringBuilder.line(key: String, value: JsonElement) { append(key).append(": ").append(value.toString()).append('\n') }

    /** Null for anything that is not a note this version can read; the file itself is left alone. */
    fun decode(text: String, expectedId: Int): StashNote? {
        val normalized = text.replace("\r\n", "\n")
        if (!normalized.startsWith("---\n")) return null
        val end = normalized.indexOf("\n---\n", 3).takeIf { it >= 0 } ?: return null
        val fields = linkedMapOf<String, JsonElement>()
        normalized.substring(4, end).split('\n').filter(String::isNotBlank).forEach { line ->
            val colon = line.indexOf(": ").takeIf { it > 0 } ?: return null
            fields[line.substring(0, colon)] = runCatching { pocketJson.parseToJsonElement(line.substring(colon + 2)) }.getOrNull() ?: return null
        }
        val id = (fields["id"] as? JsonPrimitive)?.intOrNull ?: return null
        if (id != expectedId) return null
        fun string(key: String) = (fields[key] as? JsonPrimitive)?.takeIf { it.isString }?.content
        fun long(key: String) = (fields[key] as? JsonPrimitive)?.longOrNull ?: 0
        val source = fields["source"] as? JsonObject
        return StashNote(
            id = id, title = string("title").orEmpty(), body = normalized.substring(end + 5),
            status = StashStatus.of(string("status")), pinned = (fields["pinned"] as? JsonPrimitive)?.booleanOrNull == true,
            created = long("created"), updated = long("updated"), revision = long("revision"),
            project = string("project")?.takeIf(String::isNotBlank),
            sourceChat = source?.text("chat")?.takeIf(String::isNotBlank), sourceTitle = source?.text("title")?.takeIf(String::isNotBlank),
            links = (fields["links"] as? JsonArray)?.mapNotNull(StashLink::from).orEmpty(),
            remind = (fields["remind"] as? JsonPrimitive)?.longOrNull?.takeIf { it > 0 },
            extra = fields.filterKeys { it !in known },
        )
    }
}

/** A message Codex accepted that names one or more notes. */
data class StashSent(val chat: ChatEntity, val text: String)
/** `[Stash #N]` in a draft or a message, together with the title written after it when there is one. */
data class StashToken(val start: Int, val end: Int, val id: Int)
/** What a sent message took along about a note. */
data class StashAttached(val title: String, val body: String)
/** A sent message without the notes it took along, and those notes by number. */
data class StashSentText(val text: String, val notes: Map<Int, StashAttached>)

/** The helper accepts only these image types, checked by signature as it does. */
internal fun stashImageMime(bytes: ByteArray): String? = when {
    bytes.size >= 3 && bytes[0] == 0xff.toByte() && bytes[1] == 0xd8.toByte() && bytes[2] == 0xff.toByte() -> "image/jpeg"
    bytes.size >= 8 && bytes.copyOfRange(0, 8).contentEquals(byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47, 13, 10, 26, 10)) -> "image/png"
    bytes.size >= 12 && bytes.copyOfRange(0, 4).toString(Charsets.US_ASCII) == "RIFF" && bytes.copyOfRange(8, 12).toString(Charsets.US_ASCII) == "WEBP" -> "image/webp"
    else -> null
}

/** Plain-text rules shared by the store, the AI checks, the editor and the composer. */
object StashText {
    val markerPattern = Regex("""\[Stash #(\d{1,9})]""")
    val imagePattern = Regex("""!\[[^\]\n]*]\(([^)\s]+)\)""")
    private val notePattern = Regex("""\[\[([^\[\]\n]{1,80})]]""")
    private val idPattern = Regex("""(?<![\w#&])(?<!Stash )#(\d{1,9})\b""")
    private val projectPattern = Regex("""(?<![\w@])@([^\s@#\[\]()]{1,80})""")

    fun markers(text: String): Set<Int> = markerPattern.findAll(text).mapNotNull { it.groupValues[1].toIntOrNull() }.toSet()
    fun images(text: String): List<String> = imagePattern.findAll(text).map { it.value }.toList()
    fun imagePaths(text: String): List<String> = imagePattern.findAll(text).map { it.groupValues[1] }.toList()
    fun noteLinks(text: String): List<String> = notePattern.findAll(text).map { it.groupValues[1].trim() }.toList()
    fun idLinks(text: String): List<Int> = idPattern.findAll(text).mapNotNull { it.groupValues[1].toIntOrNull() }.toList()
    fun projectMentions(text: String): List<String> = projectPattern.findAll(text).map { it.groupValues[1] }.toList()
    /** `#标签` written anywhere in a note. Digits after `#` name another note, and `# ` starts a heading: neither is a tag. */
    val tagPattern = Regex("""(?<![\w#&/])#([\p{L}_][\p{L}\p{N}_/-]{0,23})""")
    fun tags(text: String): List<String> = tagPattern.findAll(text).map { it.groupValues[1] }.distinct().toList()

    /** A file kept with the note (`[名字](N/文件)`): a recording, a document. A picture is the same with `!` in front. */
    val filePattern = Regex("""(?<!!)\[([^\]\n]*)]\((\d{1,9}/[A-Za-z0-9._-]{1,80})\)""")
    /** When a to-do is to be brought up again, written at the end of its line: `⏰ 2026-12-01 09:00`. */
    val remindPattern = Regex("""\s*⏰ ?(\d{4})-(\d{1,2})-(\d{1,2})[ T](\d{1,2}):(\d{2})(?=\s*$)""")
    private val remindFormat = java.time.format.DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm")

    /** A line as it reads: without the path of a picture or a file, and without the time it is to be brought up. */
    private fun read(line: String, picture: String, files: Boolean = true): String =
        remindPattern.replace(filePattern.replace(imagePattern.replace(line, picture)) { if (files) it.groupValues[1] else "" }, "")

    fun firstLine(body: String): String = body.lineSequence()
        .map { line -> read(line, "").trim().trimStart('#', '>', '-', '*', ' ').removePrefix("[ ] ").removePrefix("[x] ").removePrefix("[X] ").trim() }
        .firstOrNull(String::isNotBlank).orEmpty().take(80)

    /**
     * A one-line preview for list rows: no Markdown markers, no paths; a to-do is its box and its words, and one
     * without words is nothing yet. Where what the note keeps is shown beside it, [pictures] false leaves all of that unnamed.
     */
    fun preview(body: String, skipFirst: Boolean, pictures: Boolean = true): String {
        val lines = body.lineSequence().map { line ->
            taskPattern.find(line)?.let { task -> read(task.groupValues[3], "").trim().takeIf(String::isNotEmpty)?.let { (if (task.groupValues[2] == " ") "☐ " else "☑ ") + it }.orEmpty() }
                ?: read(line, if (pictures) "[图片]" else "", files = pictures).trim().trimStart('#', '>', ' ')
        }.filter(String::isNotBlank).toList()
        return lines.drop(if (skipFirst) 1 else 0).joinToString(" ").take(160)
    }

    /** `- [ ] 要做的事`, ticked as `- [x]`. `*` and `+` lists count too. */
    internal val taskPattern = Regex("""^(\s*[-*+] )\[([ xX])](?: (.*))?$""")
    private val quickTask = Regex("""^(?:\[ ?]|【 ?】|［ ?］)\s*""")
    /** A picture or a file on a line of its own stays what it is among to-dos. */
    private val attachmentLine = Regex("""^!?\[[^\]\n]*]\([^)\s]+\)$""")
    internal fun fence(line: String) = line.trimStart().startsWith("```")

    /** The time written at the end of a to-do's words, and the words without it. */
    internal fun due(words: String): Pair<String, java.time.LocalDateTime?> {
        val match = remindPattern.find(words) ?: return words.trim() to null
        val (year, month, day, hour, minute) = match.destructured
        val at = runCatching { java.time.LocalDateTime.of(year.toInt(), month.toInt(), day.toInt(), hour.toInt(), minute.toInt()) }.getOrNull()
        return if (at == null) words.trim() to null else words.removeRange(match.range).trim() to at
    }

    /** The to-do on [line] with its time set to [at], or taken away. Any other line stays as written. */
    fun remind(body: String, line: Int, at: java.time.LocalDateTime?): String {
        if (tasks(body).none { it.line == line }) return body
        val lines = body.split('\n').toMutableList()
        val bare = remindPattern.replace(lines[line], "").trimEnd()
        lines[line] = if (at == null) bare else bare + " ⏰ " + remindFormat.format(at)
        return lines.joinToString("\n")
    }

    /** Every to-do that is done, taken out of the note. */
    fun withoutDone(body: String): String {
        val done = tasks(body).filter { it.done }.mapTo(HashSet()) { it.line }
        return if (done.isEmpty()) body else body.split('\n').filterIndexed { index, _ -> index !in done }.joinToString("\n")
    }

    /** The to-dos of a note in the order they were written. One without words is not one yet; a line in a code block is code. */
    fun tasks(body: String): List<StashTask> {
        var fenced = false
        return body.split('\n').mapIndexedNotNull { index, line ->
            if (fence(line)) { fenced = !fenced; return@mapIndexedNotNull null }
            if (fenced) return@mapIndexedNotNull null
            val match = taskPattern.find(line) ?: return@mapIndexedNotNull null
            val (words, at) = due(match.groupValues[3])
            words.takeIf(String::isNotEmpty)?.let { StashTask(index, it, match.groupValues[2] != " ", at) }
        }
    }

    /** Ticks the to-do on [line], or unticks it. Any other line, and every other character, stays as written. */
    fun toggleTask(body: String, line: Int): String {
        val target = tasks(body).firstOrNull { it.line == line } ?: return body
        val lines = body.split('\n').toMutableList()
        val box = taskPattern.find(lines[line])?.groups?.get(2)?.range ?: return body
        lines[line] = lines[line].replaceRange(box, if (target.done) " " else "x")
        return lines.joinToString("\n")
    }

    /** Where the `[ ]` of a to-do line stands, counted within that line; null for any other line. */
    fun taskBox(line: String): IntRange? = taskPattern.find(line)?.takeIf { it.groupValues[3].isNotBlank() }
        ?.groups?.get(2)?.range?.let { it.first - 1..it.last + 1 }

    /** What a note says apart from its to-dos. */
    fun prose(body: String): String {
        val taken = tasks(body).mapTo(HashSet()) { it.line }
        return body.split('\n').filterIndexed { index, _ -> index !in taken }.joinToString("\n")
    }

    /** Nothing but to-dos: such a note is a list to work through, and is done when its last line is. */
    fun onlyTasks(body: String): Boolean = tasks(body).isNotEmpty() && prose(body).lineSequence().map(String::trim)
        .all { line -> line.isEmpty() || attachmentLine.matches(line) || taskPattern.matches(line) }

    /** The words of the quick line as to-dos, one for every line written. */
    fun todo(words: String): String = words.lines().map(String::trim).filter(String::isNotEmpty).joinToString("\n") { line ->
        when {
            taskPattern.matches(line) || attachmentLine.matches(line) -> line
            quickTask.containsMatchIn(line) -> "- [ ] " + quickTask.replaceFirst(line, "")
            else -> "- [ ] " + line.removePrefix("- ").removePrefix("* ")
        }
    }

    /** What the quick line keeps: to-dos when asked for, and a line begun with `[]` is one without being asked. */
    fun quick(words: String, todo: Boolean): String = if (todo) todo(words) else words.lines().joinToString("\n") { line ->
        quickTask.find(line)?.takeIf { it.value.length < line.length }?.let { "- [ ] " + line.substring(it.value.length) } ?: line
    }

    /** Polishing only corrects: a result much longer than the original is a rewrite and is not taken. */
    fun polishAcceptable(original: String, result: String) = result.length <= original.length * 1.5 + 40

    /** Every image marker of the original must survive a rewrite, character for character. */
    fun keepsImages(original: String, result: String): Boolean {
        val remaining = images(result).groupingBy { it }.eachCount().toMutableMap()
        return images(original).all { marker -> (remaining[marker] ?: 0).let { count -> if (count > 0) { remaining[marker] = count - 1; true } else false } }
    }

    /** The draft a conversation opens with when a note is implemented: the note as a token, then what to do with it. */
    fun handoff(note: StashNote, worktree: Boolean?): String = buildString {
        append(note.marker)
        when (worktree) {
            true -> append(" 请在一个新的 git worktree 里实施这条需求。")
            false -> append(" 请直接在当前项目里实施这条需求。")
            null -> {}
        }
        if (worktree != null) append("完成后用一两句话说明做了什么。")
    }

    /** A note named in a draft is its token alone; [wire] adds its words when the message leaves. */
    fun reference(note: StashNote): String = note.marker

    /**
     * The tokens of [text]. Messages written before tokens spelled the title out after the marker;
     * where [title] knows the note and the text goes on with that title, the token stands for both.
     */
    fun tokens(text: String, title: (Int) -> String?): List<StashToken> = markerPattern.findAll(text).mapNotNull { match ->
        val id = match.groupValues[1].toIntOrNull() ?: return@mapNotNull null
        val end = match.range.last + 1
        val named = title(id)?.takeIf(String::isNotBlank)?.let { " $it" }?.takeIf { text.startsWith(it, end) }
        StashToken(match.range.first, end + (named?.length ?: 0), id)
    }.toList()

    private val attachedPattern = Regex("""(?:\n{2,}|^)灵感 #(\d{1,9})：([^\n]*)((?:\n>[^\n]*)*)\s*$""")

    private fun attached(note: StashNote) = buildString {
        append("灵感 #").append(note.id).append('：').append(note.displayTitle.replace('\n', ' '))
        val body = imagePattern.replace(note.body) { "[图片]" }.trim()
        if (body.isNotBlank()) body.lines().forEach { append("\n> ").append(it) }
    }

    /**
     * The text as it is sent. The agent cannot read the phone's notes, so each note the message names
     * goes along once: its title after its marker (so the conversation reads well in any list), and its
     * words after the user's own, in a form [sent] takes off again for display.
     */
    fun wire(text: String, note: (Int) -> StashNote?): String {
        val carried = sent(text)
        val missing = markers(carried.text).filter { it !in carried.notes }.mapNotNull(note)
        if (missing.isEmpty()) return text
        var named = text.trimEnd()
        missing.forEach { added ->
            val after = named.indexOf(added.marker) + added.marker.length
            val title = " " + added.displayTitle.replace('\n', ' ')
            if (!named.startsWith(title, after)) named = named.replaceRange(after, after, title)
        }
        return buildString {
            append(named)
            missing.forEach { append("\n\n").append(attached(it)) }
        }
    }

    /** Only a note the message itself names is taken off; anything else at its end is the user's own text. */
    fun sent(text: String): StashSentText {
        var rest = text
        val notes = LinkedHashMap<Int, StashAttached>()
        while (true) {
            val match = attachedPattern.find(rest) ?: break
            val id = match.groupValues[1].toIntOrNull() ?: break
            val head = rest.substring(0, match.range.first)
            if (id in notes || id !in markers(head)) break
            notes[id] = StashAttached(match.groupValues[2].trim(),
                match.groupValues[3].lines().filter(String::isNotEmpty).joinToString("\n") { it.removePrefix(">").removePrefix(" ") })
            rest = head
        }
        return if (notes.isEmpty()) StashSentText(text, emptyMap()) else StashSentText(rest.trimEnd(), notes)
    }
}
