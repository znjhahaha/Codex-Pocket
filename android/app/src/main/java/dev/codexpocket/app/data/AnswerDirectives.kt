package dev.codexpocket.app.data

/** [text] is the copyable answer. Only a reply with review cards needs a separate display structure. */
internal data class AnswerContent(val text: String, val files: List<MentionedFile>, val commentParts: List<CodeCommentPart>? = null)

/**
 * The desktop renders `:codex-*{key="value"}` directives as chips or hides them. Markdown would
 * show them as raw text, so strip them outside code fences and keep cited files for chips.
 */
internal object AnswerDirectives {
    // `::browser-complete{title="..."}` is what Codex ends a turn in the browser with; the desktop hides it too.
    // `::review{verdict="..."}` is what a team's member ends a review with; the block it stands in says it (`TeamVerdict`).
    // `::team-member{name="..." ...}` is a member a team's lead proposes; the card beside the composer says it (`TeamProposal`).
    private val directive = Regex(""":{1,3}codex-([a-z0-9-]+)\{([^}\n]*)\}|::browser-complete\{title="(?:\\.|[^"\\\n])*"\}|::review\{\s*verdict\s*=\s*"[a-z]*"\s*\}|::team-member\{(?:"(?:\\.|[^"\\\n])*"|[^"}\n])*\}""")
    private const val BROWSER = "::browser-complete{"
    private const val REVIEW = "::review{"
    private const val TEAM = "::team-member{"
    private val attribute = Regex("""([A-Za-z_][\w-]*)\s*=\s*"([^"]*)"""")
    private val imageExtensions = setOf("png", "jpg", "jpeg", "gif", "webp", "bmp", "svg", "heic")

    fun parse(text: String): AnswerContent {
        val comments = CodeComments.split(text)
        val files = mutableListOf<MentionedFile>()
        val seen = mutableSetOf<String>()
        fun strip(source: String): String = stripLegacy(source, files, seen)
        if (comments == null) return AnswerContent(strip(text), files)
        val parts = comments.mapNotNull { part ->
            if (part is CodeCommentPart.Prose) strip(part.text).takeIf(String::isNotBlank)?.let(CodeCommentPart::Prose) else part
        }
        return AnswerContent(CodeComments.copy(parts), files, parts)
    }

    private fun stripLegacy(text: String, files: MutableList<MentionedFile>, seen: MutableSet<String>): String {
        if (!text.contains("codex-") && !text.contains(BROWSER) && !text.contains(REVIEW) && !text.contains(TEAM)) return text
        var fence: String? = null
        val lines = text.split('\n').mapNotNull { line ->
            val trimmed = line.trimStart()
            val marker = Regex("^(`{3,}|~{3,})").find(trimmed)?.value
            if (marker != null) {
                if (fence == null) fence = marker else if (marker.startsWith(fence!!)) fence = null
                return@mapNotNull line
            }
            // A broken or still streaming review is text, including apparent directives inside its attributes.
            if (fence != null || trimmed.startsWith(CodeComments.PREFIX) || (!line.contains("codex-") && !line.contains(BROWSER) && !line.contains(REVIEW) && !line.contains(TEAM))) return@mapNotNull line
            var found = false
            val stripped = directive.replace(line) { match ->
                found = true
                if (match.groupValues[1] == "file-citation") {
                    val attrs = attribute.findAll(match.groupValues[2]).associate { it.groupValues[1] to it.groupValues[2] }
                    val path = attrs["path"].orEmpty().trim()
                    if (path.isNotEmpty() && seen.add(path)) {
                        val name = path.replace('\\', '/').trimEnd('/').substringAfterLast('/')
                        files += MentionedFile(name, path, name.substringAfterLast('.', "").lowercase() in imageExtensions)
                    }
                }
                ""
            }
            // A line that held only directives disappears instead of leaving a blank paragraph.
            if (found && stripped.isBlank()) null else stripped
        }
        // Extra blank lines left behind are harmless: Markdown folds them into one paragraph break.
        return lines.joinToString("\n").trim('\n')
    }
}
