package dev.codexpocket.app.ui

import dev.codexpocket.app.data.CodeComments

/**
 * A reply that is still being written may end inside an emphasis that has not been closed yet. Until it is, the
 * opening mark is left out rather than shown as two asterisks; the words themselves are untouched.
 */
internal fun assistantStreamingText(text: String): String {
    if (text.lineSequence().count { it.trimStart().startsWith("```") } % 2 == 1) return text
    val start = text.lastIndexOf('\n') + 1
    // An odd emphasis mark can belong to a review attribute or an inline example, not the reply.
    if (text.indexOf(CodeComments.PREFIX, start) >= 0) return text
    val marks = Regex("""\*\*""").findAll(text, start).toList()
    if (marks.size % 2 == 0) return text
    val open = marks.last().range
    return text.removeRange(open.first, open.last + 1)
}

/** A standalone host display directive is not prose. Quoted, inline and fenced examples remain readable. */
internal fun assistantDisplayText(text: String): String {
    var fence: Char? = null
    var fenceLength = 0
    val directive = Regex(""" {0,3}::browser-complete\{title="(?:\\.|[^"\\])*"\}[\t ]*""")
    val fenceLine = Regex(""" {0,3}(`{3,}|~{3,})(.*)""")
    return text.lines().filter { line ->
        val marker = fenceLine.matchEntire(line)
        if (fence != null) {
            if (marker != null && marker.groupValues[1].first() == fence && marker.groupValues[1].length >= fenceLength && marker.groupValues[2].isBlank()) fence = null
            true
        } else if (marker != null) {
            fence = marker.groupValues[1].first(); fenceLength = marker.groupValues[1].length
            true
        } else !directive.matches(line)
    }.joinToString("\n").trim('\n', '\r')
}
