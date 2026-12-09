package dev.codexpocket.app.data

/**
 * A hand-over from a preview as its bubble shows it. What goes to Codex is plain text ([PreviewReport.annotations],
 * [PreviewReview.request], [PreviewReport.problems]): where the page is, each thing the reader said, and under each one
 * the element, its place and its styles. Codex needs all of it; the reader wrote only the notes. So the bubble shows a
 * link to the page and the notes, and keeps the rest behind the link.
 *
 * It is read back out of the message's own words, by the shape those three functions give it; nothing is stored beside
 * the message. Words the reader put before or after it in the draft stay as they are ([before], [after]). A change to
 * what the functions write must keep `PreviewSentTest` passing, or old and new messages fall back to plain text.
 */
data class PreviewSent(
    /** What the reader wrote above the hand-over, and what comes after it, with where that starts in the message. */
    val before: String,
    val afterStart: Int,
    val after: String,
    val kind: Kind,
    /** `localhost:5173/cart`, as it was written. */
    val address: String,
    val port: Int,
    /** "手机视口 411×668"; blank for what the page reported, which has no viewport. */
    val viewport: String,
    val entries: List<Entry>,
) {
    val path: String get() = address.removePrefix("localhost:$port").ifEmpty { "/" }
    enum class Kind { Pins, Review, Problems }

    /** One thing said: its mark (①, 1., 报错), the reader's or Codex's words, and what went along for Codex. */
    data class Entry(val mark: String, val text: String, val details: List<String>)

    /** What the link says after the address. */
    val count: String get() = when (kind) {
        Kind.Pins -> "标了 ${entries.size} 处"
        Kind.Review -> "认同 Codex 找到的 ${entries.size} 条"
        Kind.Problems -> "页面报告的 ${entries.size} 个问题"
    }

    companion object {
        private val pins = Regex("""我在预览 (localhost:(\d{1,5})\S*?)（((?:手机|桌面)视口 \d+×\d+)）上标了 \d+ 处(?:，编号和(?: \d+ 张)?附图里的红框一致(?:（[^（）\n]{1,200}）)?)?：""")
        private val review = Regex("""我让 Codex 单独检查了预览 (localhost:(\d{1,5})\S*?)（((?:手机|桌面)视口 \d+×\d+)），我认同下面 \d+ 条，请照着改(?:；附图是检查时的页面)?：""")
        private val problems = Regex("""预览 (localhost:(\d{1,5})\S*?) 时页面报告了这些问题：""")
        private val pin = Regex("""^([①②③④⑤⑥⑦⑧⑨⑩⑪⑫]|\(\d{1,2}\)) (.*)$""")
        private val issue = Regex("""^(\d{1,2})\. \[(报错|排版|交互|视觉)] (.*)$""")
        private val problem = Regex("""^- \[(报错|警告|请求)] (.*)$""")
        private val more = Regex("""^（只列出最近 \d+ 条，共 \d+ 条）$""")

        fun of(text: String): PreviewSent? {
            if ("localhost:" !in text) return null
            for ((kind, header) in listOf(Kind.Pins to pins, Kind.Review to review, Kind.Problems to problems)) {
                for (match in header.findAll(text)) {
                    // The header is a line of its own: quoted in the middle of a sentence it is only words.
                    val start = match.range.first
                    val lineEnd = match.range.last + 1
                    if ((start > 0 && text[start - 1] != '\n') || (lineEnd < text.length && text[lineEnd] != '\n')) continue
                    val port = match.groupValues[2].toIntOrNull()?.takeIf { it in 1..65535 } ?: continue
                    val path = match.groupValues[1].removePrefix("localhost:$port").ifEmpty { "/" }
                    if (PreviewReport.relativePath(path) == null) continue
                    val (entries, end) = entries(kind, text, (lineEnd + 1).coerceAtMost(text.length))
                    if (entries.isEmpty()) continue
                    val rest = text.substring(end)
                    return PreviewSent(text.substring(0, start).trimEnd(), end + (rest.length - rest.trimStart().length), rest.trim(), kind,
                        match.groupValues[1], port, if (kind == Kind.Problems) "" else match.groupValues[3], entries)
                }
            }
            return null
        }

        /** The entries from [from] on, and where the first line that is not part of them starts. */
        private fun entries(kind: Kind, text: String, from: Int): Pair<List<Entry>, Int> {
            val found = mutableListOf<Entry>()
            var position = from
            var end = from
            while (position < text.length) {
                val next = text.indexOf('\n', position).let { if (it < 0) text.length else it }
                val line = text.substring(position, next)
                val heading = when (kind) {
                    Kind.Pins -> pin.find(line)?.let { Entry(it.groupValues[1], it.groupValues[2].trim(), emptyList()) }
                    Kind.Review -> issue.find(line)?.let { Entry("${it.groupValues[1]}.", it.groupValues[3].trim(), listOf("类别：${it.groupValues[2]}")) }
                    Kind.Problems -> problem.find(line)?.let { Entry(it.groupValues[1], it.groupValues[2].trim(), emptyList()) }
                }
                when {
                    heading != null -> { found += heading; end = (next + 1).coerceAtMost(text.length) }
                    // What Codex was given about the entry above: indented under it.
                    kind != Kind.Problems && found.isNotEmpty() && line.startsWith("   ") && line.isNotBlank() -> {
                        found[found.lastIndex] = found.last().let { it.copy(details = it.details + line.trim()) }
                        end = (next + 1).coerceAtMost(text.length)
                    }
                    kind == Kind.Problems && found.isNotEmpty() && more.matches(line) -> end = (next + 1).coerceAtMost(text.length)
                    line.isBlank() -> Unit
                    else -> break
                }
                position = next + 1
            }
            return found to end.coerceAtMost(text.length)
        }
    }
}
