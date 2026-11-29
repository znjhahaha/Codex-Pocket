package dev.codexpocket.app.data

import org.commonmark.node.BlockQuote
import org.commonmark.node.FencedCodeBlock
import org.commonmark.node.IndentedCodeBlock
import org.commonmark.parser.Parser

/**
 * What the assistant suggests the user might send next. It writes them itself at the very end
 * of a reply, one per `<reply_suggestion>` line; they are shown as chips apart from the reply.
 * Only a trailing run counts: the tag quoted in the middle of a reply or in code stays text.
 */
object ReplySuggestions {
    const val TAG = "reply_suggestion"
    const val MAX = 4
    const val MAX_LENGTH = 80

    private const val OPEN = "<$TAG>"
    private const val CLOSE = "</$TAG>"
    /** A list marker some models put before each line. */
    private val marker = Regex("""^(?:[-*•]|\d+[.)])[ \t]*""")
    // Some real replies emit literal \n between the final structured tags. Recognize those
    // separators in the complete suffix only; never unescape Markdown or suggestion text.
    private const val SEPARATOR = """(?:[ \t]*(?:\r?\n|\\r\\n|\\n))+[ \t]*"""
    private const val WHOLE = """(?:[-*•][ \t]*|\d+[.)][ \t]*)?<reply_suggestion>[^<\r\n]*</reply_suggestion>"""
    private val completeTail = Regex("$SEPARATOR$WHOLE(?:$SEPARATOR$WHOLE)*[ \\t]*(?:$SEPARATOR)?$")
    private val markdown = Parser.builder().build()

    /** The reply without its trailing suggestions, including one still being streamed. */
    fun strip(text: String): String = tailStart(text)?.let { text.substring(0, it).trimEnd() } ?: text

    /** The whole suggestions at the end of [text]: at most [MAX], none longer than [MAX_LENGTH]. */
    fun of(text: String): List<String> {
        val start = tailStart(text) ?: return emptyList()
        return Regex(Regex.escape(OPEN) + "([^<]*)" + Regex.escape(CLOSE)).findAll(text, start)
            .flatMap { it.groupValues[1].lineSequence() }
            .map(String::trim).filter { it.isNotEmpty() && it.length <= MAX_LENGTH }
            .take(MAX).toList()
    }

    /**
     * Where the trailing suggestions begin, or null. Walks back over complete
     * `<tag>…</tag>` lines; the last line may also be an unfinished one (streaming).
     */
    private fun tailStart(text: String): Int? {
        if (!text.contains('<')) return null
        val start = listOfNotNull(completeTail.find(text)?.range?.first, lineTailStart(text)).minOrNull()
            ?.takeIf { text.substring(0, it).isNotBlank() } ?: return null
        // Use the same Markdown grammar as the renderer: this also protects unclosed fences
        // during streaming and lazy blockquote continuation lines, without rewriting the body.
        var node = markdown.parse(text).lastChild
        while (node != null) {
            if (node is BlockQuote || node is FencedCodeBlock || node is IndentedCodeBlock) return null
            node = node.lastChild
        }
        return start
    }

    private fun lineTailStart(text: String): Int? {
        if (!text.contains('<')) return null
        var end = text.length
        var start: Int? = null
        var last = true
        while (end > 0) {
            val lineStart = text.lastIndexOf('\n', end - 1) + 1
            val line = text.substring(lineStart, end).trim()
            val body = line.replaceFirst(marker, "")
            val whole = body.startsWith(OPEN) && body.endsWith(CLOSE) && body.indexOf('<', OPEN.length) == body.length - CLOSE.length
            val partial = last && (OPEN.startsWith(body) && body.isNotEmpty() ||
                body.startsWith(OPEN) && body.indexOf('<', OPEN.length).let { lt -> lt < 0 || CLOSE.startsWith(body.substring(lt)) })
            when {
                line.isEmpty() && start != null -> {}
                whole || partial -> start = lineStart
                else -> break
            }
            if (line.isNotEmpty()) last = false
            end = (lineStart - 1).coerceAtLeast(0)
            if (lineStart == 0) break
        }
        // Something must be said before them; a reply of suggestions only keeps its text.
        return start?.takeIf { text.substring(0, it).isNotBlank() }
    }
}
