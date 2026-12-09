package dev.codexpocket.app.data

import org.commonmark.node.AbstractVisitor
import org.commonmark.node.Document
import org.commonmark.node.Paragraph
import org.commonmark.node.Text
import org.commonmark.parser.Parser

internal data class CodeComment(val title: String, val body: String, val file: String,
    val start: Int?, val end: Int?, val priority: Int?) {
    val lines: String? get() = start?.let { if (end != null && end != it) "$it–$end" else "$it" }

    fun copyText(): String = buildString {
        priority?.let { append("[P").append(it).append("] ") }
        append(title).append('\n').append(file)
        lines?.let { append(':').append(it) }
        append('\n').append(body)
    }
}

internal sealed interface CodeCommentPart {
    data class Prose(val text: String) : CodeCommentPart
    data class Group(val comments: List<CodeComment>) : CodeCommentPart
}

/** Desktop review comments are standalone lines, not a search-and-replace over Markdown prose. */
internal object CodeComments {
    const val PREFIX = "::code-comment{"
    private val candidateLine = Regex("""(?m)^ {0,3}::code-comment\{[^\r\n]*""")
    private val priorityPrefix = Regex("""^\[P([0-3])][ \t]*""")
    private val markdown = Parser.builder().build()

    fun split(source: String): List<CodeCommentPart>? {
        if (PREFIX !in source) return null
        val candidates = candidateLine.findAll(source).mapNotNull { match ->
            parseLine(match.value.trimStart())?.let { match.range to it }
        }.toList()
        if (candidates.isEmpty()) return null

        // Classify candidate lines with Markdown itself. A token inside an inline span
        // (even across lines), fence, quote, or indented code is not top-level prose.
        var token = "\uE000pocket-review"
        while (token in source) token += "_"
        val marker = Regex(Regex.escape(token) + """(\d+)""" + "\uE001")
        val marked = buildString {
            var at = 0
            candidates.forEachIndexed { i, (range, _) ->
                append(source, at, range.first)
                append(token).append(i).append('\uE001')
                at = range.last + 1
            }
            append(source, at, source.length)
        }
        val visible = BooleanArray(candidates.size)
        markdown.parse(marked).accept(object : AbstractVisitor() {
            override fun visit(text: Text) {
                if (text.parent is Paragraph && text.parent.parent is Document) {
                    marker.findAll(text.literal).forEach { visible[it.groupValues[1].toInt()] = true }
                }
            }
        })
        if (visible.none { it }) return null

        val parts = mutableListOf<CodeCommentPart>()
        var group = mutableListOf<CodeComment>()
        var end = 0
        fun flush() {
            if (group.isNotEmpty()) {
                parts += CodeCommentPart.Group(group)
                group = mutableListOf()
            }
        }
        candidates.forEachIndexed { i, (range, comment) ->
            if (visible[i]) {
                val prose = source.substring(end, range.first)
                if (prose.isNotBlank()) { flush(); parts += CodeCommentPart.Prose(prose) }
                group += comment
                end = range.last + 1
            }
        }
        flush()
        source.substring(end).takeIf(String::isNotBlank)?.let { parts += CodeCommentPart.Prose(it) }
        return parts
    }

    fun copy(source: String): String = split(source)?.let(::copy) ?: source

    fun copy(parts: List<CodeCommentPart>): String = parts.joinToString("\n\n") {
        when (it) {
            is CodeCommentPart.Prose -> it.text.trim('\r', '\n')
            is CodeCommentPart.Group -> it.comments.joinToString("\n\n", transform = CodeComment::copyText)
        }
    }

    /** Keep the basename unless more of the path is needed to tell two files apart. */
    fun fileLabels(comments: List<CodeComment>): List<String> {
        val paths = comments.map { it.file.split('/', '\\').filter(String::isNotEmpty) }
        val byName = paths.distinct().groupBy { it.last() }
        return paths.map { path ->
            val peers = byName.getValue(path.last())
            val count = (1..path.size).firstOrNull { n ->
                peers.count { it.takeLast(n) == path.takeLast(n) } == 1
            } ?: path.size
            path.takeLast(count).joinToString("/")
        }
    }

    private fun parseLine(line: String): CodeComment? {
        var at = PREFIX.length
        fun spaces() { while (at < line.length && (line[at] == ' ' || line[at] == '\t')) at++ }
        fun take(c: Char): Boolean = if (line.getOrNull(at) == c) { at++; true } else false
        fun digits(): String { val begin = at; while (at < line.length && line[at] in '0'..'9') at++; return line.substring(begin, at) }
        fun quoted(path: Boolean): String? {
            val value = StringBuilder()
            while (at < line.length) {
                val c = line[at++]
                if (c == '"') return value.toString()
                if (c != '\\') { value.append(c); continue }
                when (val next = line.getOrNull(at++) ?: return null) {
                    '"', '\\' -> value.append(next)
                    'n', 'r', 't' -> if (path) value.append('\\').append(next)
                        else value.append(when (next) { 'n' -> '\n'; 'r' -> '\r'; else -> '\t' })
                    else -> value.append('\\').append(next)
                }
            }
            return null
        }
        val fields = mutableMapOf<String, String>()
        spaces()
        while (!take('}')) {
            val begin = at
            while (at < line.length && line[at] in 'a'..'z') at++
            val key = line.substring(begin, at)
            val numeric = key == "start" || key == "end" || key == "priority"
            if ((!numeric && key !in setOf("title", "body", "file")) || key in fields) return null
            spaces()
            if (!take('=')) return null
            spaces()
            fields[key] = if (take('"')) quoted(path = key == "file") ?: return null
                else if (numeric) digits().takeIf(String::isNotEmpty) ?: return null else return null
            val next = line.getOrNull(at)
            if (next != '}' && next != ' ' && next != '\t') return null
            spaces()
        }
        spaces()
        if (at != line.length) return null
        val rawTitle = fields["title"]?.trim()?.takeIf(String::isNotEmpty) ?: return null
        val body = fields["body"]?.takeIf(String::isNotBlank)?.replace("\r\n", "\n")?.replace('\r', '\n') ?: return null
        val file = fields["file"]?.trim()?.takeIf { it.isNotEmpty() && it.last() !in "/\\" && it.none(Char::isISOControl) } ?: return null
        val prefix = priorityPrefix.find(rawTitle)
        val title = rawTitle.substring(prefix?.range?.last?.plus(1) ?: 0).takeIf(String::isNotBlank) ?: return null
        val start = fields["start"]?.let { it.toIntOrNull()?.takeIf { n -> n > 0 } ?: return null }
        val end = fields["end"]?.let { it.toIntOrNull()?.takeIf { n -> start != null && n >= start } ?: return null }
        val priority = fields["priority"]?.let { it.toIntOrNull()?.takeIf { n -> n in 0..3 } ?: return null }
            ?: prefix?.groupValues?.get(1)?.toInt()
        return CodeComment(title, body, file, start, end, priority)
    }
}
