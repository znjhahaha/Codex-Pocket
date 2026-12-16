package dev.codexpocket.app.ui

import dev.codexpocket.app.ui.kit.*
import android.content.Context
import android.text.Spanned
import android.text.SpannedString
import android.widget.TextView
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.dp
import androidx.compose.ui.Alignment
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.viewinterop.AndroidView
import dev.codexpocket.app.R
import dev.codexpocket.app.data.AnswerContent
import dev.codexpocket.app.data.AnswerDirectives
import dev.codexpocket.app.data.CodeComment
import dev.codexpocket.app.data.CodeCommentPart
import dev.codexpocket.app.data.CodeComments
import io.noties.markwon.AbstractMarkwonPlugin
import io.noties.markwon.Markwon
import io.noties.markwon.MarkwonConfiguration
import io.noties.markwon.LinkResolverDef
import io.noties.markwon.core.MarkwonTheme
import io.noties.markwon.ext.tables.TablePlugin
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import org.commonmark.node.AbstractVisitor
import org.commonmark.node.CustomBlock
import org.commonmark.node.FencedCodeBlock
import org.commonmark.node.IndentedCodeBlock
import org.commonmark.node.Document
import org.commonmark.node.Image
import org.commonmark.node.Node
import org.commonmark.node.Heading
import org.commonmark.node.OrderedList

internal data class MarkdownPart(val spans: Spanned? = null, val code: String? = null, val language: String = "", val tableColumns: Int = 0,
    val table: MarkdownTableData? = null, val math: Boolean = false, val comments: List<CodeComment>? = null)
/** Whether two prose parts would draw alike: the same characters under the same spans. Tables, formulas and comments are never taken to. */
internal fun sameMarkdownPart(old: MarkdownPart, new: MarkdownPart): Boolean {
    val a = old.spans ?: return false
    val b = new.spans ?: return false
    if (old.math || new.math || old.table != null || new.table != null || old.comments != null || new.comments != null ||
        old.tableColumns != new.tableColumns || a.length != b.length || a.toString() != b.toString()) return false
    val x = a.getSpans(0, a.length, Any::class.java)
    val y = b.getSpans(0, b.length, Any::class.java)
    if (x.size != y.size) return false
    for (index in x.indices) {
        val p = x[index]; val q = y[index]
        if (p.javaClass != q.javaClass || a.getSpanStart(p) != b.getSpanStart(q) || a.getSpanEnd(p) != b.getSpanEnd(q) ||
            a.getSpanFlags(p) != b.getSpanFlags(q)) return false
        if (p is io.noties.markwon.core.spans.LinkSpan && p.link != (q as io.noties.markwon.core.spans.LinkSpan).link) return false
        if (p is MarkdownLinkMetadata && p.destination != (q as MarkdownLinkMetadata).destination) return false
        // What a span draws is not always in the text under it: a formula and a picture stand on a placeholder.
        when (p) {
            is InlineCodeEdgeSpan -> if (p.leading != (q as InlineCodeEdgeSpan).leading || p.trailing != q.trailing) return false
            is MarkdownLinkBadgeSpan -> if (p.badge != (q as MarkdownLinkBadgeSpan).badge) return false
            is android.text.style.ReplacementSpan, is android.text.style.DynamicDrawableSpan -> return false
        }
    }
    return true
}
internal data class MarkdownHeading(val title: String, val level: Int, val partIndex: Int, val anchor: String)
internal data class RenderedMarkdown(val source: String, val spans: Spanned, val code: List<String>, val parts: List<MarkdownPart> = emptyList(), val images: List<String> = emptyList(), val headings: List<MarkdownHeading> = emptyList(),
    val references: List<AssistantConversationLink> = emptyList())

private class MarkdownReviewBlock(val comments: List<CodeComment>) : CustomBlock()

/** All parser, visitor, highlighter and cache access is confined to this dispatcher. */
internal class MarkdownRenderCache(context: Context, foreground: Int, keyword: Int, literal: Int) {
    init { ru.noties.jlatexmath.JLatexMathAndroid.init(context) }
    private val inlineDensity = context.resources.displayMetrics.density
    private val dispatcher = Dispatchers.Default.limitedParallelism(1)
    private val cache = LinkedHashMap<String, RenderedMarkdown>(32, .75f, true)
    private var cachedCharacters = 0
    private val syntax = ReadingSyntax(foreground, keyword, literal)
    val markwon: Markwon = Markwon.builder(context)
        .usePlugin(io.noties.markwon.inlineparser.MarkwonInlineParserPlugin.create())
        .usePlugin(MarkdownMathPlugin(ReadingTypography.bodySp * context.resources.displayMetrics.scaledDensity, foreground))
        .usePlugin(TablePlugin.create { table ->
            table.tableCellPadding((8 * context.resources.displayMetrics.density).toInt())
                .tableBorderWidth(1).tableBorderColor((foreground and 0x00FFFFFF) or 0x20000000)
                .tableOddRowBackgroundColor(0).tableEvenRowBackgroundColor(0)
                .tableHeaderRowBackgroundColor((foreground and 0x00FFFFFF) or 0x08000000)
        })
        .usePlugin(object : AbstractMarkwonPlugin() {
            override fun configureSpansFactory(builder: io.noties.markwon.MarkwonSpansFactory.Builder) {
                builder.setFactory(org.commonmark.node.Code::class.java) { configuration, _ -> RoundedCodeSpan(configuration.theme()) }
                builder.appendFactory(org.commonmark.node.Link::class.java) { _, props ->
                    MarkdownLinkMetadata(io.noties.markwon.core.CoreProps.LINK_DESTINATION.require(props))
                }
            }
            override fun configureVisitor(builder: io.noties.markwon.MarkwonVisitor.Builder) {
                builder.on(org.commonmark.node.Code::class.java) { visitor, node ->
                    val start = visitor.length()
                    visitor.builder().append(node.literal)
                    visitor.setSpansForNode(node, start)
                }
            }
            override fun configureTheme(builder: MarkwonTheme.Builder) {
                val dp = context.resources.displayMetrics.density
                builder.codeTextColor(foreground).codeBackgroundColor(0).headingBreakHeight(0)
                    .headingTypeface(ReadingTypography.typeface(context, true))
                    .headingTextSizeMultipliers(ReadingTypography.headingMultipliers)
                    .blockMargin((16 * dp).toInt()).bulletWidth((4 * dp).toInt())
            }
            override fun configureConfiguration(builder: MarkwonConfiguration.Builder) {
                builder.syntaxHighlight { language, code -> syntax.spans(language, code) }
                builder.linkResolver { view, link ->
                    val handler = (view as? MarkdownView)?.onLink
                    if (handler != null) handler(link)
                    else if (link.startsWith("https://") || link.startsWith("http://")) LinkResolverDef().resolve(view, link)
                }
            }
        }).build()

    suspend fun render(messageKey: String, source: String, assistantReferences: Boolean = false, reviewComments: Boolean = false,
        answer: AnswerContent? = null): RenderedMarkdown = withContext(dispatcher) {
        val cacheKey = "$assistantReferences:$reviewComments:${answer != null}:$messageKey"
        cache[cacheKey]?.takeIf { it.source == source }?.let { return@withContext it }
        ensureActive()
        val commentParts = answer?.commentParts ?: if (reviewComments && answer == null) CodeComments.split(source) else null
        val document = if (commentParts == null) markwon.parse(answer?.text ?: source) else Document().apply {
            for (part in commentParts) when (part) {
                is CodeCommentPart.Group -> appendChild(MarkdownReviewBlock(part.comments))
                is CodeCommentPart.Prose -> {
                    // Move just the parsed Markdown nodes; code, tables, and links keep their own rendering.
                    val prose = markwon.parse(part.text)
                    while (prose.firstChild != null) appendChild(prose.firstChild)
                }
            }
        }
        decorateThreadLinks(document)
        val references = if (assistantReferences) extractAssistantReferences(document) else emptyList()
        val blocks = mutableListOf<String>()
        val images = mutableListOf<String>()
        val lists = mutableListOf<Pair<OrderedList, Int>>()
        document.accept(object : AbstractVisitor() {
            override fun visit(node: FencedCodeBlock) {
                if (node.info.trim() == "math") {
                    val formula = MathBlock("```math", "```").apply { lines.append(node.literal); closed = true }
                    node.insertBefore(formula); node.unlink()
                } else blocks += node.literal
            }
            override fun visit(node: IndentedCodeBlock) { blocks += node.literal }
            override fun visit(node: Image) { images += node.destination }
            override fun visit(node: OrderedList) { lists += node to node.startNumber; visitChildren(node) }
        })
        ensureActive()
        // Markwon advances startNumber while numbering items; restore it so the per-part render below starts at 1 again.
        val full = SpannedString(withMarkdownDecorations(markwon.render(document), inlineDensity))
        lists.forEach { (list, start) -> list.startNumber = start }
        val parts = mutableListOf<MarkdownPart>()
        val headings = mutableListOf<MarkdownHeading>()
        val usedAnchors = mutableMapOf<String, Int>()
        var prose = Document()
        fun flush() { if (prose.firstChild != null) { parts += MarkdownPart(spans = SpannedString(withMarkdownDecorations(markwon.render(prose), inlineDensity))); prose = Document() } }
        var node: Node? = document.firstChild
        while (node != null) {
            val next = node.next
            when (val current = node) {
                is MarkdownReviewBlock -> { flush(); parts += MarkdownPart(comments = current.comments) }
                is MathBlock -> {
                    flush()
                    val formula = Document().apply { appendChild(current) }
                    parts += MarkdownPart(spans = SpannedString(markwon.render(formula)), math = true)
                }
                is FencedCodeBlock -> { flush(); parts += MarkdownPart(code = current.literal, language = current.info.orEmpty().substringBefore(' ')) }
                is IndentedCodeBlock -> { flush(); parts += MarkdownPart(code = current.literal) }
                is org.commonmark.ext.gfm.tables.TableBlock -> {
                    flush()
                    val rows = mutableListOf<List<Spanned>>()
                    val headers = mutableSetOf<Int>()
                    current.accept(object : AbstractVisitor() {
                        override fun visit(node: org.commonmark.node.CustomNode) {
                            if (node is org.commonmark.ext.gfm.tables.TableRow) {
                                if (node.parent is org.commonmark.ext.gfm.tables.TableHead) headers += rows.size
                                val cells = mutableListOf<Spanned>()
                                var cell = node.firstChild
                                while (cell != null) {
                                    val document = Document()
                                    while (cell.firstChild != null) document.appendChild(cell.firstChild)
                                    cells += SpannedString(withMarkdownDecorations(markwon.render(document), inlineDensity))
                                    cell = cell.next
                                }
                                rows += cells
                            } else visitChildren(node)
                        }
                    })
                    val table = MarkdownTableData(rows, headers)
                    parts += MarkdownPart(tableColumns = table.columns, table = table)
                }
                is Heading -> {
                    flush()
                    val title = markwon.render(current).toString().trim()
                    val base = title.lowercase().replace(Regex("[^\\p{L}\\p{N}_ -]"), "").replace(' ', '-')
                    val occurrence = usedAnchors[base] ?: 0
                    usedAnchors[base] = occurrence + 1
                    headings += MarkdownHeading(title, current.level, parts.size, if (occurrence == 0) base else "$base-$occurrence")
                    prose.appendChild(current)
                    flush()
                }
                else -> prose.appendChild(current)
            }
            node = next
        }
        flush()
        // A reply being written only grows at its end. The parts before that are given the objects they already
        // had, so the views showing them are not handed the same text again and laid out again for every character.
        cache[cacheKey]?.takeIf { source.length > it.source.length && source.startsWith(it.source) }?.parts?.let { before ->
            // Never the last one: that is the part being written, and it is rendered afresh every time.
            for (index in 0 until parts.lastIndex) before.getOrNull(index)?.takeIf { sameMarkdownPart(it, parts[index]) }?.let { parts[index] = it }
        }
        val rendered = RenderedMarkdown(source, full, blocks, parts, images.distinct(), headings, references)
        ensureActive()
        cache.remove(cacheKey)?.let { cachedCharacters -= it.source.length + it.spans.length }
        val size = source.length + rendered.spans.length
        if (size <= 1_000_000) {
            cache[cacheKey] = rendered
            cachedCharacters += size
            while (cache.size > 64 || cachedCharacters > 1_000_000) {
                val oldest = cache.entries.iterator().next()
                cachedCharacters -= oldest.value.source.length + oldest.value.spans.length
                cache.remove(oldest.key)
            }
        }
        rendered
    }

    suspend fun highlight(code: String, language: String?): AnnotatedString = withContext(dispatcher) {
        ensureActive()
        syntax.spans(language, code).codeAnnotation()
    }
}

internal val LocalMarkdownCache = staticCompositionLocalOf<MarkdownRenderCache?> { null }

@Composable
internal fun ProvideMarkdownRendering(threadLinks: ThreadLinkBinding? = LocalThreadLinkBinding.current, content: @Composable () -> Unit) {
    val context = LocalContext.current
    val density = LocalDensity.current
    val foreground = Pocket.colors.ink.toArgb()
    val keyword = Pocket.colors.solid.toArgb()
    val literal = Pocket.colors.accent.toArgb()
    val renderer = remember(context, density.density, density.fontScale, foreground, keyword, literal) {
        MarkdownRenderCache(context, foreground, keyword, literal)
    }
    CompositionLocalProvider(LocalMarkdownCache provides renderer, LocalThreadLinkBinding provides threadLinks, content = content)
}

private class MarkdownView(context: Context, inkStyle: InkStyle) : TextView(context) {
    val ink = WetInk(inkStyle)
    private val mask = android.graphics.Paint().apply {
        xfermode = android.graphics.PorterDuffXfermode(android.graphics.PorterDuff.Mode.DST_OUT)
    }
    private val selection = android.graphics.Path()
    var onLink: ((String) -> Unit)? = null
    var codeBackground: Int = 0
    // Selection can request an internal scroll before Compose finishes measuring the prose.
    // Once all lines fit, vertical scrolling belongs to the surrounding transcript.
    override fun scrollTo(x: Int, y: Int) {
        val measured = layout
        val visibleHeight = height - totalPaddingTop - totalPaddingBottom
        super.scrollTo(x, if (measured != null && visibleHeight > 0 && measured.height <= visibleHeight) 0 else y)
    }
    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        super.onLayout(changed, left, top, right, bottom)
        scrollTo(scrollX, scrollY)
    }
    override fun onDraw(canvas: android.graphics.Canvas) {
        val spans = text as? Spanned
        val measured = layout
        if (spans != null && measured != null) {
            canvas.save(); canvas.translate(totalPaddingLeft.toFloat(), totalPaddingTop.toFloat())
            drawRoundedCode(canvas, measured, spans, codeBackground, resources.displayMetrics.density)
            canvas.restore()
        }
        val now = android.os.SystemClock.uptimeMillis()
        ink.expire(now)
        if (ink.runs.isEmpty() || measured == null || hasSelection()) {
            super.onDraw(canvas)
            return
        }
        // The canvas clip bounds the offscreen layer even for a very long reply.
        val layer = canvas.saveLayer(null, null)
        super.onDraw(canvas)
        canvas.translate(totalPaddingLeft.toFloat(), totalPaddingTop.toFloat())
        for (run in ink.runs) {
            if (run.end > measured.text.length) continue
            measured.getSelectionPath(run.start, run.end, selection)
            mask.alpha = ((1 - ink.opacity(now - run.time)) * 255).toInt()
            canvas.drawPath(selection, mask)
        }
        canvas.restoreToCount(layer)
        postInvalidateOnAnimation()
    }
}

@Composable
internal fun MarkdownText(text: String, messageKey: String, assistantReferences: Boolean = false, answer: AnswerContent? = null, writing: Boolean = false, widget: WidgetOwner? = null) {
    val ink = remember(messageKey) { mutableStateOf(writing) }
    if (writing && !ink.value) SideEffect { ink.value = true }
    val fading = ink.value && dev.codexpocket.app.ui.kit.rememberPocketMotion()
    val context = LocalContext.current
    val renderer = checkNotNull(LocalMarkdownCache.current)
    val color = Pocket.colors.ink.toArgb()
    val link = Pocket.colors.solid.toArgb()
    val clipboard = LocalClipboardManager.current
    var rendered by remember(renderer, messageKey, assistantReferences) { mutableStateOf<RenderedMarkdown?>(null) }
    val wanted by rememberUpdatedState(text to answer)
    LaunchedEffect(renderer, messageKey, assistantReferences) {
        // The newest text is rendered as soon as the render in hand is done, and that one is shown rather than
        // dropped: a reply written faster than it renders used to show nothing new until the writing paused.
        snapshotFlow { wanted }.conflate().collect { (source, directives) ->
            rendered = renderer.render(messageKey, source, assistantReferences, reviewComments = true, answer = directives)
        }
    }
    val current = rendered
    val parts = current?.parts.orEmpty()
    // Markdown owns its block flow. Callers may host it in a Box (plans/tool details),
    // so emitting sibling AndroidViews here would paint every heading at the same origin.
    val body: @Composable () -> Unit = { Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
    // Until the off-thread render lands, show the prose without Markdown punctuation instead of flashing `**`.
    if (current == null) {
        val preview = remember(text, answer) { markdownPreview(text, answer) }
        if (preview.isNotBlank()) PText(preview, style = Pocket.type.body)
    }
    parts.forEachIndexed { index, part ->
        key(messageKey, index) {
            if (part.comments != null) CodeCommentGroup(part.comments)
            else if (part.table != null) MarkdownTable(part.table)
            else if (part.code != null && part.language == "pocket_ui" && widget != null) {
                val spec = remember(part.code) { parseWidget(part.code) }
                val closed = current?.source.orEmpty().contains(part.code + "```")
                if (closed && spec != null) PocketWidget(widget, parts.take(index).count { it.language == "pocket_ui" }, spec)
                else if (closed || !writing) CodeBlock(part.code, part.language)
                else PSpinner()
            }
            else if (part.code != null) CodeBlock(part.code, part.language)
            else if (part.math && part.spans != null && part.spans.mathSpans().isNotEmpty()) {
                val density = LocalDensity.current
                BoxWithConstraints(Modifier.fillMaxWidth().testTag("math-block")) {
                    val width = maxOf(maxWidth, with(density) { part.spans.mathSpans().maxOf { it.naturalWidth }.toDp() })
                    Box(Modifier.horizontalScroll(rememberScrollState())) {
                        Box(Modifier.width(width)) { MarkdownSpans(part.spans, renderer, color, link) }
                    }
                }
            }
            else MarkdownSpans(part.spans ?: SpannedString(""), renderer, color, link, tableColumns = part.tableColumns, fading = fading)
        }
    }
    current?.images?.forEach { source -> RemoteTranscriptImage(source) }
    // Nested list/quote code keeps its original structure and still has an exact copy action.
    val topCodes = parts.mapNotNull { it.code }.toMutableList()
    current?.code?.forEachIndexed { index, code ->
        if (topCodes.contains(code)) topCodes.remove(code) else PocketTextButton(onClick = { clipboard.setText(AnnotatedString(code)) }) { PText(context.getString(R.string.copy_code_number, index + 1)) }
    }
    } }
    if (assistantReferences) Column(Modifier.fillMaxWidth().padding(end = 36.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (current == null || parts.isNotEmpty() || current.images.isNotEmpty())
            PSurface(Modifier.fillMaxWidth(), PocketRadii.card, Pocket.colors.surface,
                border = androidx.compose.foundation.BorderStroke(1.dp, Pocket.colors.line)) {
                Box(Modifier.padding(horizontal = 14.dp, vertical = 10.dp)) { body() }
            }
        current?.references?.forEach { reference -> key(reference.nativeId) { AssistantConversationReference(reference) } }
    } else body()
}

@Composable
internal fun MarkdownSpans(spans: Spanned, renderer: MarkdownRenderCache, color: Int, link: Int, tableColumns: Int = 0, mathFitted: Boolean = false, fading: Boolean = false, onLink: ((String) -> Unit)? = null) {
    val linkHandler = rememberMarkdownLinkHandler(onLink)
    if (tableColumns > 0) {
        BoxWithConstraints(Modifier.fillMaxWidth().padding(vertical = 6.dp)) {
            val tableWidth = maxOf(maxWidth, (tableColumns * 112).dp)
            Box(Modifier.horizontalScroll(rememberScrollState())) {
                Box(Modifier.width(tableWidth)) { MarkdownSpans(spans, renderer, color, link, onLink = onLink) }
            }
        }
        return
    }
    if (!mathFitted && spans.mathSpans().isNotEmpty()) {
        val density = LocalDensity.current
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            val width = with(density) { maxWidth.roundToPx() }
            val fitted = remember(spans, width) { spans.fitMath(width) }
            MarkdownSpans(fitted, renderer, color, link, onLink = onLink, mathFitted = true)
        }
        return
    }
    val codeBackground = Pocket.colors.fillStrong.toArgb()
    val inkStyle = LocalInkStyle.current
    AndroidView(
        factory = { MarkdownView(it, inkStyle).apply {
            typeface = ReadingTypography.typeface(it)
            textSize = ReadingTypography.bodySp
            includeFontPadding = false
            setTextIsSelectable(true)
            val metrics = paint.fontMetricsInt
            setLineSpacing((ReadingTypography.lineHeightSp * resources.displayMetrics.scaledDensity - (metrics.descent - metrics.ascent)).coerceAtLeast(0f), 1f)
            setPadding(0, 0, 0, 0)
        } },
        update = { view ->
            view.onLink = linkHandler
            view.codeBackground = codeBackground
            val padding = if (spans.getSpans(0, spans.length, io.noties.markwon.core.spans.CodeSpan::class.java).isNotEmpty())
                (4 * view.resources.displayMetrics.density).toInt() else 0
            view.setPadding(padding, padding, padding, padding)
            view.setTextColor(color)
            view.setLinkTextColor(link)
            if (!fading && view.ink.runs.isNotEmpty()) { view.ink.runs.clear(); view.invalidate() }
            if (view.tag !== spans) {
                view.ink.change(view.text, spans, android.os.SystemClock.uptimeMillis(), fading && view.tag != null)
                renderer.markwon.setParsedMarkdown(view, spans)
                view.tag = spans
            }
        },
        modifier = Modifier.fillMaxWidth(),
    )
}

@Composable
internal fun CodeBlock(code: String, language: String) {
    val clipboard = LocalClipboardManager.current
    var wrap by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf(true) }
    var copied by remember(code) { mutableStateOf(false) }
    val renderer = LocalMarkdownCache.current
    val highlighted by produceState(AnnotatedString(code.trimEnd('\n')), code, language, renderer) {
        value = renderer?.highlight(code.trimEnd('\n'), language) ?: AnnotatedString(code.trimEnd('\n'))
    }
    val display = remember(highlighted, code) { highlighted.takeIf { it.text == code.trimEnd('\n') } ?: AnnotatedString(code.trimEnd('\n')) }
    LaunchedEffect(copied) { if (copied) { kotlinx.coroutines.delay(1800); copied = false } }
    PSurface(shape = RoundedCornerShape(12.dp), color = Pocket.colors.sunken, modifier = Modifier.fillMaxWidth().padding(vertical = 8.dp).testTag("code-block")) {
        Column {
            BoxWithConstraints(Modifier.fillMaxWidth()) {
                val compact = maxWidth < 320.dp || LocalDensity.current.fontScale > 1.15f
                Row(Modifier.fillMaxWidth().padding(start = 14.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    PText(language.ifBlank { stringResource(R.string.v02_code) }, Modifier.weight(1f),
                        style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted,
                        maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis)
                    ViewerToggle(if (compact) "" else "自动换行", PocketIcons.WrapText, wrap, { wrap = !wrap }, description = "自动换行")
                    val copyLabel = stringResource(if (copied) R.string.v02_copy_done else R.string.copy_code)
                    if (compact) ActionIcon(if (copied) PocketIcons.Check else PocketIcons.ContentCopy, copyLabel,
                        onClick = { clipboard.setText(AnnotatedString(code)); copied = true })
                    else PocketTextButton(onClick = { clipboard.setText(AnnotatedString(code)); copied = true }) { PText(copyLabel) }
                }
            }
            androidx.compose.foundation.text.selection.SelectionContainer {
                PText(display, Modifier.fillMaxWidth().then(if (wrap) Modifier else Modifier.horizontalScroll(rememberScrollState())).padding(horizontal = 14.dp).padding(bottom = 14.dp), fontFamily = FontFamily.Monospace, style = Pocket.type.bodySmall, softWrap = wrap)
            }
        }
    }
}

private val previewLink = Regex("""!?\[([^\]]*)]\([^)]*\)""")
private val previewEmphasis = Regex("""(\*\*|__|~~)(.+?)\1""")
private val previewLinePrefix = Regex("""(?m)^\s{0,3}(?:#{1,6}\s+|>\s?)""")
private val previewBullet = Regex("""(?m)^(\s*)[-*+]\s+(?=\S)""")

/** Plain-text stand-in shown for the few frames before the parsed Markdown arrives. Bounded work on the UI thread. */
internal fun markdownPreview(text: String, answer: AnswerContent? = null): String {
    val head = if (text.length > 4_000) text.substring(0, 4_000) else text
    val parsed = answer?.takeIf { head.length == text.length } ?: AnswerDirectives.parse(head)
    // Don't flash raw directive syntax or open comment bodies before the card is measured.
    val prose = parsed.commentParts?.filterIsInstance<CodeCommentPart.Prose>()?.joinToString("\n") { it.text } ?: parsed.text
    return prose.replace(previewLink, "$1").replace(previewEmphasis, "$2").replace(previewLinePrefix, "")
        .replace(previewBullet, "$1• ").replace("`", "") + if (head.length < text.length) "…" else ""
}
