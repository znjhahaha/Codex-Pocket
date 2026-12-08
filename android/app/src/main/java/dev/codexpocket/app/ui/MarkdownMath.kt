package dev.codexpocket.app.ui

import android.graphics.Canvas
import android.graphics.Paint
import android.text.SpannableString
import android.text.Spanned
import android.text.style.ReplacementSpan
import io.noties.markwon.AbstractMarkwonPlugin
import io.noties.markwon.MarkwonVisitor
import io.noties.markwon.inlineparser.BackslashInlineProcessor
import io.noties.markwon.inlineparser.InlineProcessor
import io.noties.markwon.inlineparser.MarkwonInlineParserPlugin
import org.commonmark.node.*
import org.commonmark.parser.Parser
import org.commonmark.parser.block.*
import ru.noties.jlatexmath.JLatexMathDrawable
import kotlin.math.ceil

/** Parsed before CommonMark can consume TeX's escapes, underscores or braces. */
internal class MathInline(val latex: String, val source: String, val display: Boolean) : CustomNode()
internal class MathBlock(val opening: String, val closing: String) : CustomBlock() {
    val lines = StringBuilder()
    var closed = false
    val latex get() = lines.toString().trim()
    val source get() = opening + "\n" + lines + if (closed) closing else ""
}

private fun String.escapedAt(index: Int): Boolean {
    var previous = index - 1
    while (previous >= 0 && this[previous] == '\\') previous--
    return (index - previous - 1) % 2 != 0
}

private class MathInlineProcessor(private val trigger: Char) : InlineProcessor() {
    override fun specialCharacter() = trigger
    override fun parse(): Node? {
        val start = index
        val opening = when {
            input.startsWith("\\(", start) -> "\\("
            input.startsWith("\\[", start) -> "\\["
            input.startsWith("$$", start) -> "$$"
            input[start] == '$' -> "$"
            else -> return null
        }
        val closing = when (opening) { "\\(" -> "\\)"; "\\[" -> "\\]"; else -> opening }
        val body = start + opening.length
        if (body >= input.length || (opening == "$" && input[body].isWhitespace())) return null
        if (opening == "$" && Regex("""^\d[\d,.]*[；，。]""").containsMatchIn(input.substring(body))) return null
        var end = input.indexOf(closing, body)
        while (end >= 0) {
            if (opening == "$" && !input.escapedAt(end) && input.getOrNull(end + 1)?.isDigit() == true) return null
            if (!input.escapedAt(end) && (opening != "$" ||
                        (!input[end - 1].isWhitespace() && input.getOrNull(end + 1)?.isDigit() != true && input.getOrNull(end + 1) != '$'))) {
                val latex = input.substring(body, end)
                if (latex.isBlank() || (opening == "$" && '\n' in latex)) return null
                index = end + closing.length
                return MathInline(latex, input.substring(start, index), opening == "$$" || opening == "\\[")
            }
            end = input.indexOf(closing, end + closing.length)
        }
        // Unfinished TeX stays readable while streaming, including the opening escape.
        if (opening.startsWith('\\')) { index = input.length; return Text(input.substring(start)) }
        return null
    }
}

private class MathBlockParser(opening: String, closing: String) : AbstractBlockParser() {
    private val math = MathBlock(opening, closing)
    override fun getBlock(): Block = math
    override fun tryContinue(state: ParserState): BlockContinue? {
        if (math.closed) return BlockContinue.none()
        return BlockContinue.atIndex(state.index)
    }
    override fun addLine(line: CharSequence) {
        val value = line.toString()
        val end = value.indexOf(math.closing)
        if (end >= 0 && !value.escapedAt(end) && value.substring(end + math.closing.length).isBlank()) {
            math.lines.append(value.substring(0, end)); math.closed = true
        } else math.lines.append(value).append('\n')
    }
    class Factory : AbstractBlockParserFactory() {
        override fun tryStart(state: ParserState, matched: MatchedBlockParser): BlockStart? {
            if (state.indent >= 4) return BlockStart.none()
            val value = state.line.toString().substring(state.nextNonSpaceIndex)
            val opening = when { value.startsWith("\\[") -> "\\["; value.startsWith("$$") && !value.startsWith("$$$") -> "$$"; else -> return BlockStart.none() }
            val closing = if (opening == "\\[") "\\]" else "$$"
            val end = value.indexOf(closing, opening.length)
            if (end >= 0 && value.substring(end + closing.length).isNotBlank()) return BlockStart.none()
            return BlockStart.of(MathBlockParser(opening, closing))
                .atIndex(state.nextNonSpaceIndex + opening.length)
        }
    }
}

/** Vector layout is prepared on the existing Markdown worker, never on scroll/draw or through a network. */
internal class MarkdownMathPlugin(private val textSize: Float, private val foreground: Int) : AbstractMarkwonPlugin() {
    private val formulas = LinkedHashMap<String, JLatexMathDrawable?>(32, .75f, true)
    override fun configure(registry: io.noties.markwon.MarkwonPlugin.Registry) {
        registry.require(MarkwonInlineParserPlugin::class.java).factoryBuilder()
            .excludeInlineProcessor(BackslashInlineProcessor::class.java)
            .addInlineProcessor(MathInlineProcessor('\\'))
            .addInlineProcessor(BackslashInlineProcessor())
            .addInlineProcessor(MathInlineProcessor('$'))
    }
    override fun configureParser(builder: Parser.Builder) { builder.customBlockParserFactory(MathBlockParser.Factory()) }
    override fun configureVisitor(builder: MarkwonVisitor.Builder) {
        builder.on(MathInline::class.java) { visitor, node -> append(visitor, node.latex, node.source, node.display) }
        builder.on(MathBlock::class.java) { visitor, node ->
            visitor.blockStart(node)
            if (node.closed) append(visitor, node.latex, node.source, true) else visitor.builder().append(node.source)
            visitor.blockEnd(node)
        }
    }
    private fun append(visitor: MarkwonVisitor, latex: String, source: String, display: Boolean) {
        val key = "$display:$latex"
        val drawable = if (formulas.containsKey(key)) formulas[key] else {
            // TeX macro definitions alter the library's process-wide parser; messages must stay independent.
            val result = if (latex.length > 16_000 || forbidden.containsMatchIn(latex)) null else runCatching {
                JLatexMathDrawable.builder((if (display) "\\displaystyle " else "\\textstyle ") + nativeMathLatex(latex))
                    .textSize(textSize).color(foreground).padding(1).build()
            }.getOrNull()
            formulas[key] = result
            while (formulas.size > 96) formulas.remove(formulas.keys.first())
            result
        }
        if (drawable == null) { visitor.builder().append(source); return }
        val start = visitor.length()
        // A ReplacementSpan must not contain line breaks, or Android draws it once per source line.
        visitor.builder().append(source.replace('\n', ' '))
        visitor.setSpans(start, MarkdownMathSpan(latex, drawable, textSize))
    }
    companion object {
        private val forbidden = Regex("""\\(?:newcommand|renewcommand|newenvironment|renewenvironment|def|gdef|includegraphics|input|include)\b""")
    }
}

// The native engines support row breaks but not LaTeX's optional row-gap
// argument. Use their standard row spacing; retain the exact source for copy.
private val mathRowGap = Regex("""(?<!\\)(\\\\)\*?\s*\[\s*[+-]?(?:\d+(?:\.\d*)?|\.\d+)\s*(?:pt|pc|in|bp|cm|mm|dd|cc|sp|ex|em|mu)\s*\]""")
private val mathCases = Regex("""(?<!\\)\\(begin|end)\s*\{cases\}""")
internal fun nativeMathLatex(latex: String): String = mathCases.replace(mathRowGap.replace(latex) { it.groupValues[1] }) {
    // JLaTeXMath's built-in cases uses a negative gap between value and condition.
    // The usual quad keeps the condition from looking like part of the value.
    if (it.groupValues[1] == "begin") """\left\{\begin{array}{l@{\quad}l}""" else """\end{array}\right."""
}

internal class MarkdownMathSpan(val latex: String, private val drawable: JLatexMathDrawable,
    private val textSize: Float, private val maxWidth: Int = Int.MAX_VALUE) : ReplacementSpan() {
    private val graphics = MathGraphics()
    val naturalWidth get() = drawable.intrinsicWidth
    fun fitting(width: Int) = MarkdownMathSpan(latex, drawable, textSize, width.coerceAtLeast(1))
    private fun scale(paint: Paint) = minOf(paint.textSize / textSize, maxWidth.toFloat() / naturalWidth.coerceAtLeast(1))
    override fun getSize(paint: Paint, text: CharSequence, start: Int, end: Int, fm: Paint.FontMetricsInt?): Int {
        val scale = scale(paint)
        val depth = ceil(drawable.icon().iconDepth * scale).toInt()
        val ascent = -ceil((drawable.intrinsicHeight - drawable.icon().iconDepth) * scale).toInt()
        fm?.let { it.ascent = minOf(it.ascent, ascent); it.top = minOf(it.top, ascent); it.descent = maxOf(it.descent, depth); it.bottom = maxOf(it.bottom, depth) }
        return ceil(naturalWidth * scale).toInt()
    }
    override fun draw(canvas: Canvas, text: CharSequence, start: Int, end: Int, x: Float, top: Int, y: Int, bottom: Int, paint: Paint) {
        val scale = scale(paint)
        val save = canvas.save()
        canvas.translate(x, y - (drawable.intrinsicHeight - drawable.icon().iconDepth) * scale)
        canvas.scale(scale, scale)
        graphics.setCanvas(canvas)
        drawable.icon().paintIcon(null, graphics, 0, 0)
        canvas.restoreToCount(save)
    }
}

/** The library leaves its Paint in STROKE after a box/line. Text is always filled. */
private class MathGraphics : ru.noties.jlatexmath.awt.AndroidGraphics2D() {
    private var target: Canvas? = null
    private val textPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    override fun setCanvas(canvas: Canvas) { super.setCanvas(canvas); target = canvas }
    override fun drawChars(chars: CharArray, offset: Int, length: Int, x: Int, y: Int) {
        textPaint.color = color.colorInt
        font?.let { textPaint.typeface = it.typeface(); textPaint.textSize = it.size() }
        target?.drawText(chars, offset, length, x.toFloat(), y.toFloat(), textPaint)
    }
}

internal fun Spanned.mathSpans() = getSpans(0, length, MarkdownMathSpan::class.java)
internal fun Spanned.fitMath(width: Int): Spanned = if (mathSpans().isEmpty()) this else SpannableString(this).apply {
    mathSpans().forEach { span ->
        val start = getSpanStart(span); val end = getSpanEnd(span); val flags = getSpanFlags(span)
        removeSpan(span); setSpan(span.fitting(width), start, end, flags)
    }
}
