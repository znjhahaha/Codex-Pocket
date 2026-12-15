package dev.codexpocket.app.data

import kotlinx.serialization.json.*
import java.util.Locale

enum class ActivityKind { Command, Files, Tool, Web, Agents, Reasoning, Image, Commentary, Unknown }
enum class ActivityStatus { Running, Completed, Failed, Waiting, Interrupted, Unknown }
enum class WebAction { Search, Open, Find, Other }
data class ActivityOutput(val text: String = "", val truncated: Boolean = false)
/** Codex's own parse of a shell call (`commandActions`): what the command did, not how it was spelled. */
enum class StepKind { Read, ListFiles, Search, Skill, Unknown }
data class CommandStep(val kind: StepKind, val name: String = "", val path: String = "", val query: String = "", val command: String = "")
/** [display] is the command a reader recognises: native parsed actions, or the script without its shell launcher. */
data class ActivityCommand(val command: String, val cwd: String, val exitCode: Int?, val display: String = command, val durationMs: Long? = null,
    val steps: List<CommandStep> = emptyList()) {
    /** Every step is a known read/search/list: Codex renders these as exploration lines, never as a command. */
    val explored get() = steps.isNotEmpty() && steps.none { it.kind == StepKind.Unknown }
}
data class ActivityAgent(val threadId: String, val name: String, val status: ActivityStatus, val nativeStatus: String, val message: ActivityOutput)
data class PresentedActivity(
    val key: String,
    val kind: ActivityKind,
    val status: ActivityStatus,
    val title: String = "",
    val subtitle: String = "",
    val output: ActivityOutput = ActivityOutput(),
    val command: ActivityCommand? = null,
    val files: List<ActivityFile> = emptyList(),
    val agents: List<ActivityAgent> = emptyList(),
    val webAction: WebAction = WebAction.Other,
    val outputBlocks: List<ToolOutputBlock> = emptyList(),
    val computer: ComputerStep? = null,
)
/**
 * One step of Codex working the computer's screen (the bundled computer-use plugin's `cua_repl`). [title] is what the
 * model called the step for the reader, the line Codex itself shows; [browser] is what the step's result says of
 * itself: it was taken in a browser Codex is connected to, not on the desktop at large.
 */
data class ComputerStep(val title: String, val browser: Boolean, val code: String)
data class ActivitySummary(val commands: Int = 0, val files: Int = 0, val tools: Int = 0, val agents: Int = 0, val commentary: Int = 0, val reasoning: Int = 0, val failed: Int = 0,
    val web: Int = 0, val images: Int = 0, val reads: Int = 0, val searches: Int = 0, val lists: Int = 0, val skills: Int = 0,
    /** Steps on the computer's screen, and the title of the latest one that has a title. */
    val computer: Int = 0, val computerTitle: String = "") {
    /** Nothing but steps on the computer's screen (thoughts and remarks aside): Codex heads such a run with its latest step. */
    val onlyComputer: Boolean get() = computer > 0 && commands + files + tools + agents + web + images + reads + searches + lists + skills == 0
}

internal enum class CodexAppActivityIcon { Chat, Folder, Attachment, Terminal, Edit, Archive, Pin, Delete, Refresh, Settings, Wait, UpNext }
internal data class CodexAppActivityLabel(val text: String, val icon: CodexAppActivityIcon, val verbatim: Boolean = false)

/** Presentation only: native identities are retained; arbitrary arguments and JSON are never UI text. */
object NativeActivityPresentation {
    /** Legacy preview budget retained for API compatibility; projection no longer truncates text. */
    const val OUTPUT_LIMIT = 16_000

    /** Native snapshots keep output in raw; live deltas append it to text after the command. */
    fun commandOutput(item: TimelineItem): String {
        if (item.type != "commandExecution") return ""
        val raw = item.raw
        val command = raw.string("command").ifBlank { if (raw.isEmpty()) item.text.substringBefore('\n') else "" }
        return when {
            command.isNotBlank() && item.text.startsWith(command) -> {
                val start = command.length + if (item.text.startsWith("\n\n", command.length)) 2 else 0
                item.text.substring(start)
            }
            item.text.isNotBlank() -> item.text
            else -> raw.string("aggregatedOutput")
        }.ifBlank { raw.string("aggregatedOutput") }
    }

    fun attentionBoundary(item: TimelineItem): Boolean {
        val raw = item.raw
        val interaction = setOf("request_user_input", "requestUserInput", "send_user_message")
        // A failed command is finished work, not an outstanding user decision.
        // Its failure/exit code remain in the summary and expanded row.
        return state(item) in setOf(ActivityStatus.Waiting, ActivityStatus.Interrupted) ||
            raw.array("questions").isNotEmpty() || raw.obj("params").array("questions").isNotEmpty() ||
            listOf(raw.string("tool"), raw.string("name")).any { it.substringAfterLast('.') in interaction } ||
            listOf(item.type, raw.string("method")).any {
                it.contains("approval", ignoreCase = true) || it.contains("requestUserInput", ignoreCase = true)
            }
    }

    fun foldedByDefault(row: TranscriptRow): Boolean = row.items.none(::attentionBoundary) &&
        (row.completedTurn || row.items.all { state(it) in setOf(ActivityStatus.Completed, ActivityStatus.Failed) || (it.complete && state(it) !in setOf(ActivityStatus.Running, ActivityStatus.Waiting)) })

    fun groupExpanded(row: TranscriptRow, persisted: Boolean, manual: Boolean?, expandedItems: List<String>): Boolean =
        !foldedByDefault(row) || (manual ?: (persisted || row.items.any { it.key in expandedItems }))

    fun status(value: String): ActivityStatus = when (value.lowercase(Locale.ROOT)) {
        "inprogress", "in_progress", "running", "started" -> ActivityStatus.Running
        "completed", "success", "succeeded" -> ActivityStatus.Completed
        "failed", "errored", "error", "declined", "rejected" -> ActivityStatus.Failed
        "pending", "pendinginit", "waiting", "waitingonapproval", "waitingonuserinput" -> ActivityStatus.Waiting
        "interrupted", "cancelled", "canceled", "shutdown" -> ActivityStatus.Interrupted
        else -> ActivityStatus.Unknown
    }

    fun state(item: TimelineItem, completedTurn: Boolean = false): ActivityStatus {
        val raw = item.raw
        val exit = (raw["exitCode"] as? JsonPrimitive)?.intOrNull
        if (ConversationTerminals.stoppedByReader(item) && (item.complete || exit != null)) return ActivityStatus.Interrupted
        if ((item.type == "commandExecution" && exit != null && exit != 0) ||
            (item.type == "dynamicToolCall" && (raw["success"] as? JsonPrimitive)?.booleanOrNull == false) ||
            raw.obj("result").flag("isError") || raw.obj("error").string("message").isNotBlank() ||
            (item.type == "imageGeneration" && raw["failure"] is JsonObject)) return ActivityStatus.Failed
        val native = item.status.ifBlank { raw.string("status") }
        if (native.isNotBlank()) {
            val state = status(native)
            return if (completedTurn && state in setOf(ActivityStatus.Running, ActivityStatus.Waiting)) ActivityStatus.Unknown else state
        }
        return when {
            item.type == "subAgentActivity" -> status(raw.string("kind"))
            item.type == "functionCallOutput" && ((raw["output"] as? JsonPrimitive)?.isString == true || raw["output"] is JsonArray) -> ActivityStatus.Completed
            item.complete -> ActivityStatus.Completed
            completedTurn -> ActivityStatus.Unknown
            item.liveStarted -> ActivityStatus.Running
            else -> ActivityStatus.Unknown
        }
    }

    fun describe(item: TimelineItem, completedTurn: Boolean = false): PresentedActivity {
        NativeQuestionHistory.from(item)?.let { history ->
            return PresentedActivity(item.key, ActivityKind.Tool, state(item), "用户问题", output = ActivityOutput(history.text))
        }
        if (!ConversationPresentation.visible(item)) return PresentedActivity(item.key, ActivityKind.Unknown, ActivityStatus.Unknown)
        val raw = item.raw
        val state = state(item, completedTurn)
        return when (item.type) {
            "commandExecution" -> {
                // Live outputDelta appends to the model's command + initial output text.
                val command = raw.string("command").ifBlank { if (raw.isEmpty()) item.text.substringBefore('\n') else "" }
                val output = commandOutput(item)
                PresentedActivity(item.key, ActivityKind.Command, state, command, raw.string("cwd"),
                    bounded(sequenceOf(output)).let { if (raw.flag("pocketOutputTruncated")) it.copy(truncated = true) else it }, ActivityCommand(command, raw.string("cwd"), (raw["exitCode"] as? JsonPrimitive)?.intOrNull,
                        displayCommand(raw, command), (raw["durationMs"] as? JsonPrimitive)?.longOrNull?.takeIf { it >= 0 }, commandSteps(raw)))
            }
            "fileChange", "turn/diff/updated" -> PresentedActivity(item.key, ActivityKind.Files, state, files = activityFiles(item))
            "mcpToolCall", "dynamicToolCall", "functionCallOutput" -> {
                val blocks = toolOutputBlocks(item)
                val text = sequence {
                    yield(raw.obj("error").string("message"))
                    if (blocks.isNotEmpty()) {
                        yieldAll(blocks.filterIsInstance<ToolOutputBlock.Text>().map { it.text })
                    } else {
                        when (item.type) {
                            "mcpToolCall" -> {
                                val content = textContent(raw.obj("result")["content"])
                                if (content.any(String::isNotBlank)) yieldAll(content)
                                else {
                                    val structured = raw.obj("result").obj("structuredContent")
                                    // No generic tree walk: keys, argument blobs and metadata are not prose.
                                    yieldAll(sequenceOf("title", "summary", "message", "text").map { structured.string(it) })
                                }
                            }
                            "dynamicToolCall" -> yieldAll(textContent(raw["contentItems"]))
                            else -> {
                                val output = raw["output"]
                                if (output is JsonPrimitive && output.isString) yield(output.content)
                                else yieldAll(textContent(output))
                            }
                        }
                    }
                    // Legacy cache and incremental plain text remain human text, never raw.toString().
                    if (item.text.isNotBlank() && item.type != "functionCallOutput" && blocks.isEmpty()) yield(item.text)
                }
                val computer = computerStep(item)
                if (computer != null) PresentedActivity(item.key, ActivityKind.Tool, state, computer.title, output = bounded(text), outputBlocks = blocks, computer = computer)
                else PresentedActivity(item.key, ActivityKind.Tool, state,
                    raw.obj("appContext").string("actionName").ifBlank { raw.string("tool", raw.string("name")) },
                    raw.obj("appContext").string("appName").ifBlank { raw.string("server", raw.string("namespace")) }, bounded(text), outputBlocks = blocks)
            }
            "webSearch" -> {
                val action = raw.obj("action")
                val kind = when (action.string("type")) { "search" -> WebAction.Search; "openPage" -> WebAction.Open; "findInPage" -> WebAction.Find; else -> WebAction.Other }
                val queries = action.array("queries").asSequence().mapNotNull { (it as? JsonPrimitive)?.contentOrNull }.joinToString(" · ")
                val subtitle = when (kind) {
                    WebAction.Open -> action.string("url")
                    WebAction.Find -> listOf(action.string("pattern"), action.string("url")).filter(String::isNotBlank).joinToString(" · ")
                    else -> queries.ifBlank { action.string("query").ifBlank { raw.string("query") } }
                }
                // Search results are opaque upstream. Only documented human fields are displayed.
                val results = raw.array("results").asSequence().flatMap { result ->
                    val record = result.asObject()
                    sequenceOf(record.string("title"), record.string("url"), record.string("snippet"))
                }
                PresentedActivity(item.key, ActivityKind.Web, state, subtitle = subtitle, output = bounded(results), webAction = kind)
            }
            "collabAgentToolCall", "subAgentActivity" -> PresentedActivity(item.key, ActivityKind.Agents, state,
                title = raw.string("tool", raw.string("kind")),
                output = bounded(sequenceOf(raw.string("prompt"))), agents = agents(item))
            "reasoning" -> PresentedActivity(item.key, ActivityKind.Reasoning, state, output = bounded(sequenceOf(item.summaryParts.filter(String::isNotBlank).joinToString("\n\n"))))
            "agentMessage" -> PresentedActivity(item.key, ActivityKind.Commentary, state, output = bounded(sequenceOf(item.text)))
            "imageView", "imageGeneration" -> PresentedActivity(item.key, ActivityKind.Image, state,
                subtitle = raw.string("path", raw.string("savedPath")), output = bounded(sequenceOf(raw.string("revisedPrompt"), raw.obj("failure").string("message"))),
                outputBlocks = toolOutputBlocks(item))
            else -> PresentedActivity(item.key, ActivityKind.Unknown, state)
        }
    }

    /** The broker marks the outer exec result when it replaces the original image-view steps. */
    internal fun viewedGallerySize(item: TimelineItem): Int {
        if (item.type != "functionCallOutput" || !item.raw.flag("pocketViewedImageGallery")) return 0
        return item.raw.array("toolOutputBlocks").count { it.asObject().string("type") == "image" }
    }

    fun summary(items: List<TimelineItem>): ActivitySummary {
        var result = ActivitySummary()
        val nativeFiles = mutableMapOf<String, Int>()
        val latestDiff = mutableMapOf<String, TimelineItem>()
        items.filter(ConversationPresentation::visible).forEach { item ->
            val viewed = viewedGallerySize(item)
            result = if (viewed > 0) result.copy(images = result.images + viewed) else when (item.type) {
                "commandExecution" -> {
                    val steps = commandSteps(item.raw)
                    if (steps.isNotEmpty() && steps.none { it.kind == StepKind.Unknown }) result.copy(
                        reads = result.reads + steps.count { it.kind == StepKind.Read },
                        searches = result.searches + steps.count { it.kind == StepKind.Search },
                        lists = result.lists + steps.count { it.kind == StepKind.ListFiles },
                        skills = result.skills + steps.count { it.kind == StepKind.Skill })
                    else result.copy(commands = result.commands + 1)
                }
                "fileChange" -> {
                    nativeFiles[item.turnId] = nativeFiles.getOrDefault(item.turnId, 0) + item.raw.array("changes").count { it is JsonObject }
                    result
                }
                "turn/diff/updated" -> { latestDiff[item.turnId] = item; result }
                "collabAgentToolCall", "subAgentActivity" -> result.copy(agents = result.agents + 1)
                "agentMessage" -> result.copy(commentary = result.commentary + 1)
                "reasoning" -> result.copy(reasoning = result.reasoning + 1)
                "webSearch" -> result.copy(web = result.web + 1)
                "imageView", "imageGeneration" -> result.copy(images = result.images + 1)
                else -> computerStep(item)?.let { step ->
                    result.copy(computer = result.computer + 1, computerTitle = step.title.ifBlank { result.computerTitle })
                } ?: result.copy(tools = result.tools + 1)
            }
            if (state(item) == ActivityStatus.Failed) result = result.copy(failed = result.failed + 1)
        }
        // A turn diff is a cumulative snapshot, not another edit. Preserve every event,
        // but count only native changes or the latest aggregate when those are unavailable.
        return result.copy(files = nativeFiles.values.sum() + latestDiff.entries.sumOf { (turn, diff) ->
            if (turn in nativeFiles) 0 else activityFiles(diff).size
        })
    }

    /**
     * A call of the computer-use plugin's `cua_repl`, known by its server or its plugin and never by what it was given.
     * Its `title` is written by the model for the reader and is the only argument that is ever shown as a label.
     */
    fun computerStep(item: TimelineItem): ComputerStep? {
        if (item.type !in setOf("mcpToolCall", "dynamicToolCall", "functionCallOutput")) return null
        val raw = item.raw
        val server = raw.string("server").ifBlank { raw.string("namespace") }.removePrefix("mcp__")
        val plugin = raw.string("pluginId")
        if (server != "cua_repl" && !plugin.startsWith("unified-computer-use@") && !plugin.startsWith("computer-use@")) return null
        val arguments = toolArguments(raw)
        val code = arguments.string("code")
        val title = arguments.string("title").lineSequence().map(String::trim).firstOrNull(String::isNotEmpty).orEmpty().take(80)
        // The surface a step ran on is said by its result (`codex/browserUse`, `codex/toolSurface.kind`), never guessed from its code.
        val meta = raw.obj("result").obj("_meta")
        val browser = (meta["codex/browserUse"] as? JsonPrimitive)?.booleanOrNull == true || meta.obj("codex/toolSurface").string("kind") == "browserUse"
        return ComputerStep(title, browser, code)
    }

    /** What a step on the computer is called when the model gave it no title. */
    fun computerLabel(step: ComputerStep, state: ActivityStatus): String {
        if (step.title.isNotBlank()) return step.title
        val action = if (step.browser) "使用浏览器" else "使用电脑"
        return when (state) {
            ActivityStatus.Running -> "正在$action"
            ActivityStatus.Completed -> "已$action"
            ActivityStatus.Waiting -> "等待$action"
            else -> action
        }
    }

    private fun toolArguments(raw: JsonObject): JsonObject = when (val given = raw["arguments"]) {
        is JsonObject -> given
        is JsonPrimitive -> if (given.isString) runCatching { Json.parseToJsonElement(given.content) as? JsonObject }.getOrNull() else null
        else -> null
    } ?: JsonObject(emptyMap())

    /** Only an identified native Codex app call gets an action label; app display metadata is not identity. */
    internal fun codexAppLabel(item: TimelineItem, state: ActivityStatus): CodexAppActivityLabel? {
        if (item.type !in setOf("mcpToolCall", "dynamicToolCall", "functionCallOutput")) return null
        val raw = item.raw
        val namespace = raw.string("server").ifBlank { raw.string("namespace") }
        val tool = raw.string("tool").ifBlank { raw.string("name") }
        val name = when {
            namespace == "codex_app" -> tool.removePrefix("codex_app.").removePrefix("mcp__codex_app__")
            namespace.isBlank() || namespace == "functions" -> when {
                tool.startsWith("codex_app.") -> tool.removePrefix("codex_app.")
                tool.startsWith("mcp__codex_app__") -> tool.removePrefix("mcp__codex_app__")
                else -> return null
            }
            else -> return null
        }
        // Only the reader-facing status is a label. Never substitute history_summary for a cleared status.
        if (name == "update_up_next") {
            val status = toolArguments(raw)["status"]
            val message = (status as? JsonPrimitive)?.takeIf { it.isString }?.content?.trim().orEmpty()
            if (message.isNotEmpty() && state in setOf(ActivityStatus.Running, ActivityStatus.Completed)) {
                return CodexAppActivityLabel(message, CodexAppActivityIcon.UpNext, verbatim = true)
            }
        }
        // Read only the direction of known toggles. Paths, prompts, IDs and other arguments never become labels.
        fun option(key: String): Boolean? = (raw.obj("arguments")[key] as? JsonPrimitive)?.takeUnless { it.isString }?.booleanOrNull
        val (action, icon) = when (name) {
            "update_up_next" -> "更新下一步" to CodexAppActivityIcon.UpNext
            "list_threads" -> "列出聊天" to CodexAppActivityIcon.Chat
            "list_archived_threads" -> "列出已归档聊天" to CodexAppActivityIcon.Archive
            "read_thread" -> "读取聊天" to CodexAppActivityIcon.Chat
            "list_projects" -> "列出项目" to CodexAppActivityIcon.Folder
            "list_attachments" -> "列出附件" to CodexAppActivityIcon.Attachment
            "read_thread_terminal" -> "读取终端" to CodexAppActivityIcon.Terminal
            "set_thread_title" -> "重命名聊天" to CodexAppActivityIcon.Edit
            "set_thread_archived" -> when (option("archived")) {
                true -> "归档聊天"; false -> "恢复聊天"; null -> "更新聊天归档状态"
            } to CodexAppActivityIcon.Archive
            "set_thread_pinned" -> when (option("pinned")) {
                true -> "置顶聊天"; false -> "取消置顶聊天"; null -> "更新聊天置顶状态"
            } to CodexAppActivityIcon.Pin
            "set_thread_read_state" -> when (option("read")) {
                true -> "将聊天标为已读"; false -> "将聊天标为未读"; null -> "更新聊天阅读状态"
            } to CodexAppActivityIcon.Chat
            "navigate_to_codex_page" -> "打开聊天" to CodexAppActivityIcon.Chat
            "delete_thread" -> "删除聊天" to CodexAppActivityIcon.Delete
            "move_thread_to_project" -> "调整聊天所属项目" to CodexAppActivityIcon.Folder
            "create_attachment" -> "添加附件" to CodexAppActivityIcon.Attachment
            "remove_attachment" -> "移除附件" to CodexAppActivityIcon.Attachment
            "check_app_update" -> "检查应用更新" to CodexAppActivityIcon.Refresh
            // A wait can return on a timeout; completion describes the progress check, not the watched work.
            "wait_threads" -> "检查聊天进度" to CodexAppActivityIcon.Wait
            "update_sidebar_preferences" -> "调整侧栏设置" to CodexAppActivityIcon.Settings
            else -> return null
        }
        val label = when (state) {
            ActivityStatus.Running -> "正在$action"
            ActivityStatus.Completed -> "已$action"
            ActivityStatus.Failed -> "${action}失败"
            ActivityStatus.Waiting -> "等待$action"
            ActivityStatus.Interrupted -> {
                val cancelled = item.status.ifBlank { raw.string("status") }.lowercase(Locale.ROOT) in setOf("cancelled", "canceled")
                "$action · ${if (cancelled) "已取消" else "已中断"}"
            }
            ActivityStatus.Unknown -> action
        }
        return CodexAppActivityLabel(label, icon)
    }

    fun commandSteps(raw: JsonObject): List<CommandStep> = raw.array("commandActions").mapNotNull { element ->
        val action = element as? JsonObject ?: return@mapNotNull null
        val command = action.string("command", action.string("cmd"))
        val path = action.string("path")
        when (action.string("type")) {
            "read" -> {
                val name = action.string("name").ifBlank { path.substringAfterLast('/').substringAfterLast('\\') }
                skillName(path, name)?.let { CommandStep(StepKind.Skill, it, path, command = command) } ?: CommandStep(StepKind.Read, name, path, command = command)
            }
            "listFiles", "list_files" -> CommandStep(StepKind.ListFiles, path = path, command = command)
            "search" -> CommandStep(StepKind.Search, path = path, query = action.string("query"), command = command)
            else -> CommandStep(StepKind.Unknown, command = command)
        }
    }

    /** `…/skills/<name>/SKILL.md` is a skill load, which Codex names by the skill rather than the file. */
    fun skillName(path: String, name: String): String? {
        if (!name.equals("SKILL.md", ignoreCase = true)) return null
        val parts = path.replace('\\', '/').split('/').filter(String::isNotBlank)
        if (parts.size < 3 || !parts[parts.size - 3].equals("skills", ignoreCase = true)) return null
        return parts[parts.size - 2]
    }

    // Codex launches every command through a shell; the launcher and its flags carry no meaning for a reader.
    private val shells = setOf("pwsh", "powershell", "cmd", "bash", "zsh", "sh")
    private val scriptFlags = setOf("-command", "-c", "/c", "-lc")

    /** Native `commandActions` first (what Codex itself shows), then the script without its shell launcher. */
    fun displayCommand(raw: JsonObject, command: String): String {
        val parsed = raw.array("commandActions").mapNotNull { (it as? JsonObject)?.string("command")?.trim()?.takeIf(String::isNotBlank) }.distinct()
        if (parsed.isNotEmpty()) return parsed.joinToString(" && ")
        val text = command.trim()
        val quoted = text.startsWith('"')
        val end = if (quoted) text.indexOf('"', 1) else text.indexOf(' ').let { if (it < 0) text.length else it }
        if (end < 0) return text
        val executable = text.substring(if (quoted) 1 else 0, end)
        if (executable.substringAfterLast('\\').substringAfterLast('/').lowercase(Locale.ROOT).removeSuffix(".exe") !in shells) return text
        var rest = text.substring(minOf(text.length, end + if (quoted) 1 else 0)).trimStart()
        var previousWasFlag = false
        repeat(10) {
            val token = rest.substringBefore(' ')
            val after = rest.substringAfter(' ', "").trimStart()
            val flag = token.startsWith('-') || token.startsWith('/')
            when {
                token.lowercase(Locale.ROOT) in scriptFlags -> {
                    val script = after.trim()
                    val unquoted = when {
                        script.length >= 2 && script.first() == '"' && script.last() == '"' ->
                            // Launcher argv is JSON/C-style escaped inside double quotes.
                            script.substring(1, script.length - 1).replace("\\\\", "\u0000").replace("\\\"", "\"").replace("\u0000", "\\")
                        script.length >= 2 && script.first() == '\'' && script.last() == '\'' -> script.substring(1, script.length - 1)
                        else -> script
                    }
                    return unquoted.trim().ifBlank { text }
                }
                flag -> previousWasFlag = true
                previousWasFlag -> previousWasFlag = false // value of an option such as -ExecutionPolicy Bypass
                else -> return text
            }
            if (after.isEmpty()) return text
            rest = after
        }
        return text
    }

    /**
     * The one line a reader recognises a script by. Here-string and quote openers such as `@'` or a lone
     * `"` carry no meaning, so the first line with a letter or digit is used instead.
     */
    fun headline(script: String): String {
        val lines = script.lineSequence().map(String::trim).filter(String::isNotBlank).toList()
        return (lines.firstOrNull { line -> line.any(Char::isLetterOrDigit) } ?: lines.firstOrNull()).orEmpty()
    }

    /** Compact elapsed time in the Codex desktop style: 840ms, 3s, 1m 5s, 2h 4m. */
    fun duration(ms: Long): String = when {
        ms < 1_000 -> "${ms}ms"
        ms < 60_000 -> "${ms / 1_000}s"
        ms < 3_600_000 -> "${ms / 60_000}m ${(ms / 1_000) % 60}s".removeSuffix(" 0s")
        else -> "${ms / 3_600_000}h ${(ms / 60_000) % 60}m".removeSuffix(" 0m")
    }

    /** Parent-call lifecycle is distinct from the state of its receivers. No identifiers in labels. */
    fun agentCallLabel(value: PresentedActivity): String {
        val count = value.agents.size
        val target = if (count > 0) " $count 个智能体" else "智能体"
        val action = when (value.title) {
            "spawnAgent" -> "创建"
            "sendInput", "sendMessage", "interacted" -> "发送消息"
            "resumeAgent" -> "恢复"
            "wait" -> "等待"
            "closeAgent" -> "关闭"
            "interruptAgent", "interrupted" -> "中断"
            "followupTask" -> "继续任务"
            "listAgents" -> "查看"
            "started" -> return "${target}开始工作".trim()
            "completed" -> return "${target}已完成".trim()
            else -> return "智能体协作"
        }
        return when (value.status) {
            ActivityStatus.Completed -> "已$action$target"
            ActivityStatus.Running -> "正在$action$target"
            ActivityStatus.Waiting -> "等待$action$target"
            ActivityStatus.Failed -> "$action${target}失败"
            ActivityStatus.Interrupted -> "$action$target · 已中断"
            ActivityStatus.Unknown -> "$action$target"
        }
    }

    /** Child identity/state only; the collab call's lifecycle belongs to the parent tool call. */
    fun agents(item: TimelineItem): List<ActivityAgent> {
        val raw = item.raw
        if (item.type == "subAgentActivity") {
            val id = raw.agentString("agentThreadId").takeIf(String::isNotBlank) ?: return emptyList()
            // `interacted` records contact, not a state transition. Preserve an earlier child state.
            val kind = raw.agentString("kind").takeIf { it in setOf("started", "completed", "interrupted") }.orEmpty()
            return listOf(ActivityAgent(id, raw.agentString("agentPath"), status(kind), kind, ActivityOutput()))
        }
        if (item.type != "collabAgentToolCall") return emptyList()
        val states = raw.obj("agentsStates")
        val sender = raw.agentString("senderThreadId")
        val ids = (raw.array("receiverThreadIds").mapNotNull { (it as? JsonPrimitive)?.takeIf { value -> value.isString }?.content } + states.keys)
            .filter { it.isNotBlank() && it != sender }.distinct()
        return ids.map { id ->
            val agent = states.obj(id)
            // Current CollabAgentState has status/message; retain direct names from older caches.
            val name = agent.agentString("name").ifBlank { agent.agentString("nickname") }
            val nativeStatus = agent.agentString("status")
            ActivityAgent(id, name, status(nativeStatus), nativeStatus, bounded(sequenceOf(agent.agentString("message"))))
        }
    }

    private fun textContent(value: JsonElement?): Sequence<String> = (value as? JsonArray).orEmpty().asSequence().mapNotNull {
        val part = it as? JsonObject ?: return@mapNotNull null
        part.string("text").takeIf { _ -> part.string("type") in setOf("text", "inputText", "input_text") }
    }

    // Responses are bounded at transport/read boundaries. Presentation never cuts human text:
    // compact lines ellipsize in Compose; expanded details retain the exact native payload.
    private fun bounded(parts: Sequence<String>): ActivityOutput =
        ActivityOutput(parts.filter(String::isNotBlank).joinToString("\n"))
}
