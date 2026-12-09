package dev.codexpocket.app.data

import kotlinx.serialization.json.*

/**
 * A command a conversation left running: a dev server, a watcher, a long build. [processId] is Codex's own name for it
 * (never an OS PID) and the only thing a stop is addressed to; [itemId] is the command's row in the conversation,
 * which is where its output keeps arriving.
 */
data class RunningTerminal(val processId: String, val itemId: String, val command: String, val cwd: String,
    val cpuPercent: Double? = null, val rssKb: Long? = null,
    /** Codex listed it just now. False: only the conversation's own rows say so, and they may be behind. */
    val listed: Boolean = false)

/**
 * What is known of the open conversation's terminals. [supported] is null until the computer has been asked, false
 * when its Codex (or the bridge it was started with) cannot say; then the conversation's rows are all there is.
 */
data class TerminalsState(val chat: ThreadKey? = null, val listed: List<RunningTerminal> = emptyList(), val supported: Boolean? = null,
    val stopping: Set<String> = emptySet(), val readAt: Long = 0,
    /** When each process was first seen, so that a command that is over in a moment is never announced. */
    val seenAt: Map<String, Long> = emptyMap(),
    /** The panel is open: read more often, and keep the numbers moving. */
    val watched: Boolean = false)

/** A confirmed stop belongs to its native row and chat. Older preferences contained the row ID alone. */
internal data class StoppedTerminalRow(val chat: ThreadKey?, val itemId: String) {
    fun preference(): String = chat?.let { JsonArray(listOf(JsonPrimitive(it.encoded), JsonPrimitive(itemId))).toString() } ?: itemId

    companion object {
        fun fromPreference(value: String): StoppedTerminalRow = if (!value.startsWith('[')) StoppedTerminalRow(null, value)
        else runCatching {
            val row = pocketJson.parseToJsonElement(value).jsonArray
            StoppedTerminalRow(ThreadKey.decode(row[0].jsonPrimitive.content), row[1].jsonPrimitive.content)
        }.getOrElse { StoppedTerminalRow(null, value) }
    }
}

object ConversationTerminals {
    const val LIST = "thread/backgroundTerminals/list"
    const val STOP = "thread/backgroundTerminals/terminate"
    /** A command still inside the turn that started it is called a terminal only once it has run this long. */
    const val SETTLE_MILLIS = 4_000L
    /** How often a list that has something in it is read again; with the panel open; and when it is empty. */
    const val BUSY_MILLIS = 5_000L
    const val WATCHED_MILLIS = 2_000L
    const val IDLE_MILLIS = 45_000L
    /** The last lines of output the panel shows: enough to see where a server is, never a whole log. */
    const val TAIL_LINES = 60
    const val TAIL_CHARS = 6_000

    fun parse(row: JsonObject): RunningTerminal? {
        val process = row.string("processId"); val item = row.string("itemId")
        if (process.isBlank() || process.length > 64 || item.isBlank()) return null
        return RunningTerminal(process, item, row.string("command"), row.string("cwd"),
            (row["cpuPercent"] as? JsonPrimitive)?.doubleOrNull?.takeIf { it.isFinite() && it >= 0 },
            (row["rssKb"] as? JsonPrimitive)?.longOrNull?.takeIf { it >= 0 }, listed = true)
    }

    /** The mark on the row of a command the reader stopped from the panel. Local to this phone; never sent anywhere. */
    const val STOPPED = "pocketStopped"
    internal const val STOP_ITEM = "pocketTerminalItem"
    const val STOPPED_KEPT = 64

    /** A terminal the reader ended is not a command that failed, whatever exit code its end left behind. */
    fun stoppedByReader(item: TimelineItem) = item.type == "commandExecution" && item.raw.flag(STOPPED)

    /** The conversation with the rows of the commands in [itemIds] marked as stopped by the reader. */
    fun markStopped(timeline: NativeTimeline, itemIds: Set<String>): NativeTimeline {
        if (itemIds.isEmpty() || timeline.items.values.none { it.type == "commandExecution" && it.itemId in itemIds && !it.raw.flag(STOPPED) }) return timeline
        return timeline.copy(items = LinkedHashMap(timeline.items).apply {
            entries.forEach { entry ->
                val item = entry.value
                if (item.type == "commandExecution" && item.itemId in itemIds && !item.raw.flag(STOPPED))
                    entry.setValue(item.copy(raw = JsonObject(item.raw + (STOPPED to JsonPrimitive(true)))))
            }
        })
    }

    /** The command's row, wherever in the conversation it is. */
    fun item(timeline: NativeTimeline, terminal: RunningTerminal): TimelineItem? =
        timeline.items.values.lastOrNull { it.type == "commandExecution" && it.itemId == terminal.itemId }

    internal fun runningProcess(type: String, raw: JsonObject, status: String = raw.string("status")) =
        type == "commandExecution" && raw.string("processId").isNotBlank() && status == "inProgress" &&
            (raw["exitCode"] as? JsonPrimitive)?.intOrNull == null

    private fun running(item: TimelineItem) = !item.complete &&
        runningProcess(item.type, item.raw, item.status.ifBlank { item.raw.string("status") })

    /** What the conversation's own rows show as still going, for a computer that cannot be asked. */
    fun observed(timeline: NativeTimeline): List<RunningTerminal> = timeline.items.values.filter(::running)
        .filter { it.turnId != timeline.activeTurn }
        .map { RunningTerminal(it.raw.string("processId"), it.itemId, it.raw.string("command"), it.raw.string("cwd")) }
        .distinctBy { it.processId }

    /**
     * The terminals to show. Codex's list wins where there is one; a command of the turn that is still running is
     * left out until it has been going for [SETTLE_MILLIS], so `npm test` does not raise and drop the capsule.
     */
    fun shown(state: TerminalsState, timeline: NativeTimeline, chat: ThreadKey?, now: Long): List<RunningTerminal> {
        if (chat == null) return emptyList()
        if (state.chat != chat || state.supported != true) return observed(timeline)
        return state.listed.filter { terminal ->
            val turn = item(timeline, terminal)?.turnId
            turn == null || turn != timeline.activeTurn || now - (state.seenAt[terminal.processId] ?: now) >= SETTLE_MILLIS
        }
    }

    /** The command as a reader knows it: Codex's own parse, or the script without its shell launcher. */
    fun display(timeline: NativeTimeline, terminal: RunningTerminal): String {
        val raw = item(timeline, terminal)?.raw ?: buildJsonObject {}
        return NativeActivityPresentation.displayCommand(raw, terminal.command.ifBlank { raw.string("command") }).ifBlank { terminal.command }
    }

    /** The end of what the terminal has printed. Control sequences are taken out; they are a screen's, not a reader's. */
    fun tail(timeline: NativeTimeline, terminal: RunningTerminal): String {
        val item = item(timeline, terminal) ?: return ""
        val text = plain(NativeActivityPresentation.commandOutput(item).takeLast(TAIL_CHARS * 2))
        val lines = text.trimEnd().lines()
        return lines.takeLast(TAIL_LINES).joinToString("\n").takeLast(TAIL_CHARS)
    }

    private val escapes = Regex("\\u001B\\[[0-?]*[ -/]*[@-~]|\\u001B\\][^\\u0007\\u001B]*(\\u0007|\\u001B\\\\)|\\u001B[@-Z\\\\-_]")
    /** Colour and cursor sequences removed, and a line that was redrawn in place kept as its last drawing. */
    fun plain(text: String): String = escapes.replace(text, "").replace("\r\n", "\n").split('\n')
        .joinToString("\n") { line -> line.substringAfterLast('\r') }

    private const val LOCAL_AUTHORITY = """(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1?])(?::|：)([0-9]{1,5})(?=$|[\s/?#<>"',;)\]}!，。；）]|\.(?=\s|$))"""
    private val local = Regex("(?:https?://)?$LOCAL_AUTHORITY", RegexOption.IGNORE_CASE)
    // Take the whole URL before considering bare authorities: local-looking characters can be in
    // another host's URL path or query rather than an address the terminal advertised.
    private val addresses = Regex(
        """(?<![\p{L}\p{N}_.@/%+\-])[a-z][a-z0-9+.-]*://[^\s<>"'，。；]+|(?<![\p{L}\p{N}_.@:/%+\-])$LOCAL_AUTHORITY""",
        RegexOption.IGNORE_CASE)
    /** Ports a piece of output names on this computer itself, in the order they were named, latest last. */
    fun ports(text: String): List<Int> = addresses.findAll(plain(text)).mapNotNull {
        local.matchAt(it.value, 0)?.groupValues?.get(1)?.toIntOrNull()
    }
        .filter { it in 1..65535 }.toList().asReversed().distinct().asReversed()

    // A port a server was told to listen on, or said it listens on, without writing an address out.
    private val flagged = Regex("""(?<![\w-])(?:--port|--listen|--http-port)(?:=|\s+)([0-9]{4,5})(?![\w.:-])|\bPORT=([0-9]{4,5})(?![\w.])|\bhttp\.server(?:\s+-\S+(?:\s+[^\s-]\S*)?)*\s+([0-9]{4,5})(?![\w.])""")
    // `-p 3000` and `-l 3000` are a port only for something that serves: `mkdir -p 2026` and `git log -p` are not.
    private val short = Regex("""(?<![\w-])-[pl](?:=|\s+)([0-9]{4,5})(?![\w.:-])""")
    private val serving = Regex("""\b(?:serve|server|http-server|live-server|vite|next|nuxt|astro|webpack|parcel|uvicorn|gunicorn|hypercorn|flask|runserver|rails|php|hugo|jekyll|storybook|wrangler|dev|start|preview)\b""", RegexOption.IGNORE_CASE)
    private val spoken = Regex("""\bport[:\s]+([0-9]{2,5})(?![\w.])""", RegexOption.IGNORE_CASE)
    private fun numbers(regex: Regex, text: String) = regex.findAll(text).mapNotNull { match -> match.groupValues.drop(1).firstOrNull(String::isNotEmpty)?.toIntOrNull() }
        .filter { it in 1..65535 }.toList()

    /**
     * The pages a terminal is serving, likeliest first: an address it printed (the latest one), a port it said it
     * listens on, then the port its command line asked for. `python -m http.server 4173` prints no address at all
     * once requests scroll its first line away, and names no host to begin with.
     */
    fun served(command: String, output: String): List<Int> {
        val line = plain(command)
        val bare = if (Regex("""\bhttp\.server\b""").containsMatchIn(line) && numbers(flagged, line).isEmpty()) listOf(8000) else emptyList()
        val asked = numbers(flagged, line) + if (serving.containsMatchIn(line)) numbers(short, line) else emptyList()
        return (ports(output).asReversed() + numbers(spoken, plain(output)).asReversed() + ports(line).asReversed() + asked + bare).distinct()
    }

    /** An event after which the list is worth reading again: a command began or ended, or a turn did. */
    fun touches(event: JsonObject): Boolean = when (event.string("method")) {
        "item/started", "item/completed" -> event.obj("params").obj("item").string("type") == "commandExecution"
        "turn/completed", "turn/started", "item/commandExecution/terminalInteraction" -> true
        else -> false
    }

    /** When the list is due: at once after a change, often while something runs or is watched, seldom otherwise. */
    fun due(state: TerminalsState, chat: ThreadKey, dirty: Boolean, now: Long): Boolean {
        if (state.chat != chat || dirty || state.supported == null) return true
        val every = when { state.watched -> WATCHED_MILLIS; state.listed.isNotEmpty() -> BUSY_MILLIS; else -> IDLE_MILLIS }
        return now - state.readAt >= every
    }

    fun memory(rssKb: Long): String = when {
        rssKb >= 1024 * 1024 -> String.format(java.util.Locale.ROOT, "%.1f GB", rssKb / 1024.0 / 1024.0)
        rssKb >= 1024 -> "${Math.round(rssKb / 1024.0)} MB"
        else -> "$rssKb KB"
    }
}
