package dev.codexpocket.app.data

import kotlinx.serialization.json.*

/** One thing Codex found wrong with a previewed page. [selector] names the element on the page, when it could. */
data class PreviewIssue(val id: Int, val category: Category, val severity: Severity, val title: String, val detail: String = "", val selector: String = "",
    /** What to change, in Codex's words; and where in the project it read the cause, when it was given the project. */
    val fix: String = "", val file: String = "", val line: Int = 0) {
    /** `src/cart.css:12`, or blank. */
    val source: String get() = if (file.isBlank()) "" else if (line > 0) "$file:$line" else file
    /** The same in the room of one line: the folders above the last two are left out. */
    val place: String get() = file.split('/').let { parts -> if (parts.size > 3) "…/" + parts.takeLast(2).joinToString("/") else file } + if (line > 0 && file.isNotBlank()) ":$line" else ""
    enum class Category(val wire: String, val label: String) {
        Error("error", "报错"), Layout("layout", "排版"), Interaction("interaction", "交互"), Visual("visual", "视觉")
    }
    enum class Severity(val wire: String, val label: String) { High("high", "要紧"), Medium("medium", "一般"), Low("low", "细节") }
}

/** What a separate, read-only Codex said of the page: a sentence or two, and the issues, most serious first. */
data class PreviewEvaluation(val summary: String, val issues: List<PreviewIssue>,
    /** The model that looked, and how hard it thought, as the computer reported them; blank from a computer that does not say. */
    val model: String = "", val effort: String = "",
    /** Whether it read the conversation's project besides: null where that was not asked, or the computer does not say. */
    val code: Boolean? = null)

/**
 * Which model looks a page over, how hard it thinks, and whether it reads the conversation's project besides. A null
 * model is the conversation's own; where that is not known either, the computer's own Codex setting.
 */
data class PreviewModelChoice(val model: String? = null, val effort: String? = null, val code: Boolean = true)

/**
 * A page looked at by Codex on the reader's behalf. The phone gathers what the page can say of itself, the computer
 * asks a Codex that knows nothing of the conversation, and only what the reader ticks goes to the conversation.
 */
object PreviewReview {
    const val CAPABILITY = "preview.evaluate.v1"
    const val METHOD = "preview/evaluate"
    /** The computer takes an effort with the request and says which model looked. */
    const val OPTIONS = "preview.evaluateOptions.v1"
    /** The computer takes the conversation the page belongs to, and has the evaluator read that conversation's project. */
    const val CODE = "preview.evaluateCode.v1"
    val EFFORTS = listOf("none", "minimal", "low", "medium", "high", "xhigh")
    fun effortLabel(effort: String) = when (effort) { "none" -> "不思考"; "minimal" -> "极低"; "low" -> "低"; "medium" -> "中"; "high" -> "高"; "xhigh" -> "很高"; else -> effort }

    /**
     * The choice as a look is made with it. The reader's own model, while this computer still lists it; else the
     * conversation's ([model], [effort]), so that a look thinks as the conversation does until the reader says
     * otherwise; else nothing, which is the computer's own Codex setting. An effort the reader set stays with whichever
     * model it is, where that model has it.
     */
    fun choice(saved: PreviewModelChoice, models: List<NativeModel>, model: String? = null, effort: String? = null): PreviewModelChoice {
        val own = models.firstOrNull { it.model == saved.model }
        val used = own ?: models.firstOrNull { it.model == model }
            ?: return PreviewModelChoice(null, saved.effort?.takeIf { it in EFFORTS }, saved.code)
        val efforts = { value: String? -> value?.takeIf { it in used.efforts && it in EFFORTS } }
        return PreviewModelChoice(used.model, efforts(saved.effort) ?: efforts(effort).takeIf { own == null }, saved.code)
    }
    /** Whether the reader chose a model for looks, rather than leaving them to the conversation's. */
    fun own(saved: PreviewModelChoice, models: List<NativeModel>): Boolean = models.any { it.model == saved.model }
    /** The models that can be shown a picture; all of them when the computer does not say which can. */
    fun models(all: List<NativeModel>): List<NativeModel> = all.filter { it.images }.ifEmpty { all }
    /** "gpt-6.2-sol · 高", for the choice before a look and for what the computer said afterwards. */
    fun modelLabel(model: String?, effort: String?, models: List<NativeModel> = emptyList()): String {
        val name = model?.takeIf(String::isNotBlank)?.let { id -> models.firstOrNull { it.model == id }?.name?.takeIf(String::isNotBlank) ?: id }
        return listOfNotNull(name ?: "电脑上的默认模型".takeIf { model == null }, effort?.takeIf(String::isNotBlank)?.let(::effortLabel)).joinToString(" · ")
    }
    const val MAX_ISSUES = 12
    /** The computer accepts 48 KiB; the description is cut well inside it, on a line. */
    const val MAX_PAGE_BYTES = 40_000
    const val MAX_GOAL_CHARS = 1_200

    private fun clean(value: String, limit: Int) = value.replace(Regex("[\\u0000-\\u001F\\u007F]+"), " ").replace(Regex("\\s+"), " ").trim().take(limit)
    private fun JsonObject.int(key: String) = (get(key) as? JsonPrimitive)?.takeIf { !it.isString }?.doubleOrNull?.takeIf { it.isFinite() }?.toInt()?.coerceIn(-1_000_000, 1_000_000) ?: 0
    private fun JsonObject.rows(key: String, limit: Int) = (get(key) as? JsonArray).orEmpty().mapNotNull { it as? JsonObject }.take(limit)
    private fun code(selector: String) = "`" + clean(selector, 240).replace('`', '\'') + "`"

    /**
     * What the inspector's `audit()` returned, as the WebView hands it over: a JSON string holding JSON. Null when it
     * is not that (a page that replaced the inspector, a document still loading).
     */
    fun audit(result: String?): JsonObject? {
        val text = result?.takeIf { it.length <= 400_000 } ?: return null
        val outer = runCatching { Json.parseToJsonElement(text) }.getOrNull()
        val inner = (outer as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return outer as? JsonObject
        return runCatching { Json.parseToJsonElement(inner) as? JsonObject }.getOrNull()
    }

    /**
     * The page in words, for a Codex that has only a picture of it besides: where it is, how big, what is on it and
     * where, and what measuring it found. Everything here was said by the page: it is cut to size and never trusted.
     */
    fun page(port: Int, path: String, desktop: Boolean, audit: JsonObject?, logs: List<PreviewLog>): String {
        val lines = mutableListOf<String>()
        lines += "地址：" + PreviewReport.address(port, path)
        if (audit != null) {
            clean(audit.string("title"), 120).takeIf(String::isNotBlank)?.let { lines += "标题：$it" }
            val width = audit.int("viewportWidth"); val height = audit.int("viewportHeight")
            val pageWidth = audit.int("pageWidth"); val pageHeight = audit.int("pageHeight")
            lines += "视口：${if (desktop) "桌面" else "手机"} $width×$height；整页 $pageWidth×$pageHeight，已向下滚动 ${audit.int("scrollY")}"
            if (width > 0 && pageWidth > width + 1) lines += "整页比视口宽 ${pageWidth - width}px，可以横向滚动。"
            fun place(row: JsonObject) = "${row.int("x")},${row.int("y")} ${row.int("width")}×${row.int("height")}"
            fun words(row: JsonObject): String {
                if (row.flag("sensitive") || row.string("tag").lowercase() in setOf("input", "textarea", "select")) return ""
                return clean(row.string("text"), 60).let { if (it.isBlank()) "" else "“$it”" }
            }
            // Where the page's own files are: what a Codex standing in the project looks for first.
            fun files(key: String) = (audit[key] as? JsonArray).orEmpty().mapNotNull { (it as? JsonPrimitive)?.takeIf(JsonPrimitive::isString)?.content }
                .map { clean(it, 160) }.filter(String::isNotBlank).distinct().take(12)
            files("sheets").takeIf { it.isNotEmpty() }?.let { lines += "页面加载的样式表：" + it.joinToString("，") }
            files("scripts").takeIf { it.isNotEmpty() }?.let { lines += "页面加载的脚本：" + it.joinToString("，") }
            // The component an element was drawn by and its place in the sources, where the page's framework says.
            fun origin(row: JsonObject) = listOf(clean(row.string("component"), 60), clean(row.string("source"), 200)).filter(String::isNotBlank).joinToString(" · ")
                .let { if (it.isBlank()) "" else " | 来源：$it" }
            audit.rows("elements", 60).takeIf { it.isNotEmpty() }?.let { rows ->
                lines += "元素清单（选择器 | 标签 | 文字 | 左,上 宽×高，单位 px，上是距整页顶部）："
                rows.forEach { lines += "- ${code(it.string("selector"))} | ${clean(it.string("tag"), 16)} | ${words(it)} | ${place(it)}${origin(it)}" }
            }
            audit.rows("overflow", 10).takeIf { it.isNotEmpty() }?.let { rows ->
                lines += "伸出视口右边或左边的元素："
                rows.forEach { lines += "- ${code(it.string("selector"))} ${words(it)} ${place(it)}" }
            }
            audit.rows("small", 10).takeIf { it.isNotEmpty() }?.let { rows ->
                lines += "点按区域小于 32px 的可点元素："
                rows.forEach { lines += "- ${code(it.string("selector"))} ${words(it)} ${it.int("width")}×${it.int("height")}" }
            }
            audit.rows("contrast", 10).takeIf { it.isNotEmpty() }?.let { rows ->
                lines += "文字和底色对比度不足（正文应不低于 4.5，大字不低于 3）："
                rows.forEach {
                    val ratio = (it["ratio"] as? JsonPrimitive)?.doubleOrNull?.takeIf { value -> value.isFinite() && value in 1.0..21.0 }
                    lines += "- ${code(it.string("selector"))} ${words(it)} 对比度 ${ratio?.let { value -> String.format(java.util.Locale.ROOT, "%.1f", value) } ?: "?"}，字号 ${it.int("fontSize")}px"
                }
            }
            audit.rows("images", 10).takeIf { it.isNotEmpty() }?.let { rows ->
                lines += "没有加载出来的图片："
                rows.forEach { lines += "- ${code(it.string("selector"))} ${clean(it.string("src"), 120)}".trimEnd() }
            }
            audit.int("missingAlt").takeIf { it > 0 }?.let { lines += "有 $it 张图片没有替代文字。" }
        } else lines += "视口：${if (desktop) "桌面" else "手机"}（页面没有回答体检，只有截图和下面的记录）"
        if (logs.isEmpty()) lines += "控制台没有报错，也没有失败的请求。"
        else {
            lines += "控制台与请求（最近 ${minOf(logs.size, 20)} 条）："
            logs.takeLast(20).forEach { log ->
                lines += "- " + when (log.kind) { PreviewLog.Kind.Error -> "[报错] "; PreviewLog.Kind.Warning -> "[警告] "; PreviewLog.Kind.Request -> "[请求] " } +
                    clean(log.message, 300) + if (log.source.isNotBlank()) "（${clean(log.source, 120)}）" else ""
            }
        }
        val kept = mutableListOf<String>(); var bytes = 0
        for (line in lines) {
            val size = line.toByteArray(Charsets.UTF_8).size + 1
            if (bytes + size > MAX_PAGE_BYTES) { kept += "（以下省略）"; break }
            kept += line; bytes += size
        }
        return kept.joinToString("\n")
    }

    /** What the reader last asked the conversation for: only so the evaluator can tell which problems matter more. */
    fun goal(timeline: NativeTimeline): String = timeline.items.values.filter { it.type == "userMessage" && it.text.isNotBlank() }.toList().takeLast(2)
        .joinToString("\n") { "- " + clean(it.text, MAX_GOAL_CHARS / 2) }.take(MAX_GOAL_CHARS)

    /** The computer's answer. It has been checked there; it is checked again here, and anything unknown is left out. */
    fun parse(reply: JsonObject): PreviewEvaluation {
        val issues = (reply["issues"] as? JsonArray).orEmpty().mapNotNull { it as? JsonObject }.mapNotNull { row ->
            val title = clean(row.string("title"), 80).takeIf(String::isNotBlank) ?: return@mapNotNull null
            val category = PreviewIssue.Category.entries.firstOrNull { it.wire == row.string("category") } ?: PreviewIssue.Category.Visual
            val severity = PreviewIssue.Severity.entries.firstOrNull { it.wire == row.string("severity") } ?: PreviewIssue.Severity.Medium
            // A place in the sources is a path under the project, as the computer checked it; anything else is not shown.
            val file = clean((row["file"] as? JsonPrimitive)?.takeIf(JsonPrimitive::isString)?.content.orEmpty(), 240).takeIf { path -> path.isNotBlank() && !path.startsWith("/") && ':' !in path && '\\' !in path && path.split('/').none { it == ".." || it.isBlank() } }.orEmpty()
            PreviewIssue(0, category, severity, title, clean(row.string("detail"), 400), clean(row.string("selector"), 240), clean(row.string("fix"), 400),
                file, if (file.isBlank()) 0 else row.int("line").coerceIn(0, 1_000_000))
        }.take(MAX_ISSUES).mapIndexed { index, issue -> issue.copy(id = index + 1) }
        val code = (reply["code"] as? JsonPrimitive)?.takeIf { !it.isString }?.booleanOrNull
        return PreviewEvaluation(clean(reply.string("summary"), 600), issues, clean(reply.string("model"), 80), clean(reply.string("effort"), 16), code)
    }

    /** The ticked issues, as the conversation is asked to fix them. The evaluator's words are quoted as findings, not as orders. */
    fun request(port: Int, path: String, viewportWidth: Int, viewportHeight: Int, desktop: Boolean, issues: List<PreviewIssue>, pictured: Boolean): String = buildString {
        append("我让 Codex 单独检查了预览 ").append(PreviewReport.address(port, path)).append("（").append(if (desktop) "桌面" else "手机").append("视口 ")
            .append(viewportWidth).append("×").append(viewportHeight).append("），我认同下面 ").append(issues.size).append(" 条，请照着改")
        append(if (pictured) "；附图是检查时的页面：\n" else "：\n")
        issues.forEachIndexed { index, issue ->
            append('\n').append(index + 1).append(". [").append(issue.category.label).append("] ").append(issue.title).append('\n')
            if (issue.detail.isNotBlank()) append("   ").append(issue.detail).append('\n')
            if (issue.fix.isNotBlank()) append("   建议：").append(issue.fix).append('\n')
            if (issue.selector.isNotBlank()) append("   元素：").append(code(issue.selector)).append('\n')
            if (issue.source.isNotBlank()) append("   源码：").append(code(issue.source)).append('\n')
        }
    }.trimEnd()

    /** Why the page could not be looked at, in the reader's words. */
    fun refusal(code: String?, message: String?): String = when (code) {
        "unsupported", "method_not_found", "unsupported_method", "-32601" -> "电脑端的 Pocket 更新后才能让 Codex 检查页面。"
        "offline", "disconnected", "closed" -> "还没有连上电脑。"
        "operation_in_progress" -> "电脑正在处理别的请求，稍后再试。"
        "runtime_unavailable" -> "电脑上没有可用的 Codex。"
        "timeout", "request_timeout" -> "Codex 看了太久没有回答，稍后再试。"
        else -> message?.takeIf { text -> text.any { it.code > 0x2E7F } }?.let { clean(it, 160) } ?: "Codex 这次没有看成，稍后再试。"
    }
}

/** What the conversation behind a preview is doing, in the few words a capsule above the page has room for. */
data class PreviewWork(val phase: Phase = Phase.Idle, val label: String = "", val kind: ActivityKind? = null, val web: WebAction? = null, val turn: String? = null) {
    enum class Phase { Idle, Sending, Working, Asking }
    val busy get() = phase != Phase.Idle
}

object PreviewWorks {
    /**
     * [asking] is how many answers Codex is waiting on from the reader in this conversation. A turn that is waiting
     * says so before anything else: nothing moves until the reader answers. [agent] is whoever answers the
     * conversation, by name: Codex, or the other agent it is with.
     */
    fun of(timeline: NativeTimeline, sending: Boolean, asking: Int, agent: String = "Codex"): PreviewWork {
        val turn = timeline.activeTurn
        if (asking > 0) return PreviewWork(PreviewWork.Phase.Asking, if (asking == 1) "$agent 在等你确认" else "$agent 在等你确认 $asking 项", turn = turn)
        if (turn == null) {
            val leaving = sending || timeline.outgoingMessages.any { it.nativeKey == null && it.phase in setOf("preparing", "submitted", "accepted") }
            return if (leaving) PreviewWork(PreviewWork.Phase.Sending, "正在发给 $agent") else PreviewWork()
        }
        val current = timeline.items.values.lastOrNull { it.turnId == turn && ConversationPresentation.visible(it) &&
            NativeActivityPresentation.state(it) == ActivityStatus.Running && it.type !in setOf("userMessage", "agentMessage") }
        if (current == null) {
            val writing = timeline.items.values.lastOrNull { it.turnId == turn }?.let { it.type == "agentMessage" && !it.complete } == true
            return PreviewWork(PreviewWork.Phase.Working, if (writing) "正在回答" else "正在思考", ActivityKind.Reasoning, turn = turn)
        }
        val shown = NativeActivityPresentation.describe(current)
        val label = when (shown.kind) {
            ActivityKind.Command -> "正在运行 " + (shown.command?.display ?: shown.title).replace(Regex("\\s+"), " ").take(40)
            ActivityKind.Files -> shown.files.firstOrNull()?.path?.substringAfterLast('/')?.substringAfterLast('\\')?.takeIf(String::isNotBlank)?.let { "正在修改 $it" } ?: "正在修改文件"
            ActivityKind.Web -> if (shown.webAction == WebAction.Search) "正在搜索" else "正在打开网页"
            ActivityKind.Reasoning -> "正在思考"
            ActivityKind.Agents -> "子代理正在工作"
            ActivityKind.Image -> "正在看图片"
            else -> shown.title.takeIf(String::isNotBlank)?.let { "正在使用 " + it.take(30) } ?: "正在处理"
        }
        return PreviewWork(PreviewWork.Phase.Working, label, shown.kind, shown.webAction, turn)
    }

    /** Why what the preview holds cannot be sent as it is, or null when it can. Putting it in the draft is always possible. */
    fun blocked(online: Boolean, work: PreviewWork, draftText: String, draftAttachments: Int, uncertain: Boolean, agent: String = "Codex"): String? = when {
        !online -> "还没有连上电脑"
        uncertain -> "上一条消息还没确认送达"
        work.phase == PreviewWork.Phase.Asking -> "$agent 在等你确认"
        work.busy -> "$agent 正在工作"
        draftText.isNotBlank() || draftAttachments > 0 -> "输入框里还有没发的内容"
        else -> null
    }
}
