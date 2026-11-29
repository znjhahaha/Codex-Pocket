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
    /** Fields written by a later version are kept as they were. */
    val extra: Map<String, JsonElement> = emptyMap(),
) {
    val blank get() = title.isBlank() && body.isBlank()
    val displayTitle get() = title.ifBlank { StashText.firstLine(body) }.ifBlank { "无标题" }
    val marker get() = "[Stash #$id]"
}

private fun JsonObject.text(key: String) = (this[key] as? JsonPrimitive)?.contentOrNull.orEmpty()

/**
 * `N.md`: a front matter of `key: <one JSON value>` lines between `---` fences, then the Markdown body.
 * One value per line keeps the file readable and diffable while any text survives exactly.
 */
object StashFile {
    private val known = setOf("id", "title", "status", "pinned", "created", "updated", "revision", "project", "source", "links")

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
            extra = fields.filterKeys { it !in known },
        )
    }
}

/** A message Codex accepted that names one or more notes. */
data class StashSent(val chat: ChatEntity, val text: String)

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

    fun firstLine(body: String): String = body.lineSequence()
        .map { line -> imagePattern.replace(line, "").trim().trimStart('#', '>', '-', '*', ' ').removePrefix("[ ] ").removePrefix("[x] ").trim() }
        .firstOrNull(String::isNotBlank).orEmpty().take(80)

    /** A one-line preview for list rows: no Markdown markers, no image paths. */
    fun preview(body: String, skipFirst: Boolean): String {
        val lines = body.lineSequence().map { imagePattern.replace(it, "[图片]").trim().trimStart('#', '>', ' ') }.filter(String::isNotBlank).toList()
        return lines.drop(if (skipFirst) 1 else 0).joinToString(" ").take(160)
    }

    /** Polishing only corrects: a result much longer than the original is a rewrite and is not taken. */
    fun polishAcceptable(original: String, result: String) = result.length <= original.length * 1.5 + 40

    /** Every image marker of the original must survive a rewrite, character for character. */
    fun keepsImages(original: String, result: String): Boolean {
        val remaining = images(result).groupingBy { it }.eachCount().toMutableMap()
        return images(original).all { marker -> (remaining[marker] ?: 0).let { count -> if (count > 0) { remaining[marker] = count - 1; true } else false } }
    }

    /** What a conversation receives when the note is implemented or referenced: the agent cannot read the phone's files. */
    fun handoff(note: StashNote, worktree: Boolean?): String = buildString {
        append(note.marker).append(' ').append(note.displayTitle).append("\n\n")
        val body = imagePattern.replace(note.body) { "[图片]" }.trim()
        if (body.isNotBlank()) append(body).append("\n\n")
        when (worktree) {
            true -> append("请在一个新的 git worktree 里实施上面这条需求。")
            false -> append("请直接在当前项目里实施上面这条需求。")
            null -> {}
        }
        if (worktree != null) append("完成后用一两句话说明做了什么。")
    }.trimEnd()

    fun reference(note: StashNote): String = buildString {
        append(note.marker).append(' ').append(note.displayTitle)
        val body = imagePattern.replace(note.body) { "[图片]" }.trim()
        if (body.isNotBlank()) append('\n').append(body.lines().joinToString("\n") { "> $it" })
        append('\n')
    }
}
