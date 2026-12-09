package dev.codexpocket.app.ui

import dev.codexpocket.app.ui.kit.*
import androidx.compose.foundation.clickable
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.InlineTextContent
import androidx.compose.foundation.text.appendInlineContent
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.vector.rememberVectorPainter
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.*
import androidx.compose.ui.text.input.*
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import dev.codexpocket.app.data.*

internal val ReferenceBlue = Color(0xFF3078D0)
internal fun referenceIcon(type: String) = when (type) {
    "stash" -> PocketIcons.Lightbulb
    "skill" -> PocketIcons.Cube
    "mention" -> PocketIcons.Link
    "directory" -> PocketIcons.Folder
    else -> PocketIcons.Description
}

/** Rendering adds icon slots only. The actual TextFieldValue never changes or loses its IME composition. */
internal class ReferenceVisualTransformation(private val spans: List<ReferenceSpan>, private val color: Color) : VisualTransformation {
    override fun filter(text: AnnotatedString): TransformedText {
        val valid = validReferenceSpans(text.text, spans)
        val offsets = ReferenceOffsetMap(text.length, valid)
        val annotated = buildAnnotatedString {
            var cursor = 0
            valid.forEach { span ->
                append(text.subSequence(cursor, span.start))
                pushStyle(SpanStyle(color = color))
                append('\u2003') // An em-sized space is painted with the actual outline vector glyph.
                append(text.subSequence(span.start, span.end))
                pop()
                cursor = span.end
            }
            append(text.subSequence(cursor, text.length))
        }
        return TransformedText(annotated, object : OffsetMapping {
            override fun originalToTransformed(offset: Int) = offsets.originalToTransformed(offset)
            override fun transformedToOriginal(offset: Int) = offsets.transformedToOriginal(offset)
        })
    }
}

/** Keep this editor inside ONE outer verticalScroll, unconstrained in its text direction.
 * The vector drawing and hit testing therefore share CoreTextField's layout/scroll coordinates.
 * Short taps reveal metadata; drags/long presses still belong to the native text selection/IME editor.
 */
@Composable
internal fun ReferenceEditor(value: TextFieldValue, onValueChange: (TextFieldValue) -> Unit,
    spans: List<ReferenceSpan>, modifier: Modifier = Modifier, minLines: Int = 1, readOnly: Boolean = false,
    decorationBox: @Composable (innerTextField: @Composable () -> Unit) -> Unit = { it() },
    onMetadataOpenChange: (Boolean) -> Unit = {}) {
    val valid = remember(value.text, spans) { validReferenceSpans(value.text, spans) }
    val title = rememberThreadTitles()
    val notes = LocalStash.current?.store?.notes?.collectAsState()?.value.orEmpty()
    val threads = remember(value.text, valid, title, value.composition, notes) {
        val held = valid.map { it.start until it.end } + listOfNotNull(value.composition?.let { it.min until it.max })
        val stash = stashEditorTokens(value.text, notes, held)
        (threadTextLinks(value.text, held + stash.map { it.link.start until it.link.end }).map { EditorThreadLink(it, title(it)) } + stash)
            .sortedBy { it.link.start }
    }
    val transformed = remember(valid, threads) { ThreadLinkVisualTransformation(ReferenceVisualTransformation(valid, ReferenceBlue), threads, ReferenceBlue) }
    val display = remember(value.annotatedString, transformed) { transformed.filter(value.annotatedString) }
    val renderedText = display.text.text
    val currentRenderedText by rememberUpdatedState(renderedText)
    var layout by remember { mutableStateOf<TextLayoutResult?>(null) }
    var anchor by remember { mutableStateOf<Rect?>(null) }
    var selected by remember { mutableStateOf<ReferenceSpan?>(null) }
    var selectedStash by remember { mutableStateOf<Int?>(null) }
    val painters = valid.map { rememberVectorPainter(referenceIcon(it.reference.string("type"))) }
    val threadPainter = rememberVectorPainter(PocketIcons.Link2)
    val stashPainter = rememberVectorPainter(PocketIcons.Lightbulb)
    val currentSpans by rememberUpdatedState(valid)
    val currentTokens by rememberUpdatedState(threads)
    val currentDisplay by rememberUpdatedState(display)
    val reportMetadata by rememberUpdatedState(onMetadataOpenChange)
    val inputActive by rememberUpdatedState(LocalPocketInputActive.current)
    val closeMetadata: () -> Unit = { selected = null; reportMetadata(false) }
    LaunchedEffect(valid) { if (selected != null && selected !in valid) closeMetadata() }
    DisposableEffect(Unit) { onDispose { if (selected != null) reportMetadata(false) } }
    BasicTextField(value, { onValueChange(editThreadLinkToken(value, it, threads)) }, modifier.onGloballyPositioned { anchor = it.boundsInRoot() }
        .drawWithContent {
            drawContent()
            val result = layout ?: return@drawWithContent
            if (result.layoutInput.text.text != renderedText) return@drawWithContent
            valid.forEachIndexed { index, span ->
                val box = result.getBoundingBox(display.offsetMapping.originalToTransformed(span.start) - 1)
                val size = minOf(box.width, box.height) * .85f
                translate(box.left + (box.width - size) / 2, box.top + (box.height - size) / 2) {
                    with(painters[index]) { draw(Size(size, size), colorFilter = ColorFilter.tint(ReferenceBlue)) }
                }
            }
            threads.forEach { thread ->
                val box = result.getBoundingBox(display.offsetMapping.originalToTransformed(thread.link.start) - 1)
                val size = minOf(box.width, box.height) * .85f
                translate(box.left + (box.width - size) / 2, box.top + (box.height - size) / 2) {
                    with(if (thread.stash != null) stashPainter else threadPainter) { draw(Size(size, size), colorFilter = ColorFilter.tint(ReferenceBlue)) }
                }
            }
        }.pointerInput(readOnly) {
            if (readOnly) return@pointerInput
            awaitEachGesture {
                val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                // Sample at event time: a nested modal may cover us before our recomposition.
                if (!inputActive() || selected != null || selectedStash != null) return@awaitEachGesture
                val result = layout?.takeIf { it.layoutInput.text.text == currentRenderedText }
                // A note's token opens the note's words; a conversation's title stays plain text to edit.
                val note = result?.let { textLayout ->
                    val offset = textLayout.getOffsetForPosition(down.position)
                    currentTokens.firstOrNull { token -> token.stash != null &&
                        offset in (currentDisplay.offsetMapping.originalToTransformed(token.link.start) - 1)..currentDisplay.offsetMapping.originalToTransformed(token.link.end) &&
                        textLayout.getBoundingBox(offset).contains(down.position) }
                }
                if (note != null) {
                    val up = waitForUpOrCancellation(pass = PointerEventPass.Initial)
                    if (up != null && inputActive() && selectedStash == null &&
                        up.uptimeMillis - down.uptimeMillis < viewConfiguration.longPressTimeoutMillis) {
                        up.consume(); selectedStash = note.stash; reportMetadata(true)
                    }
                    return@awaitEachGesture
                }
                val hit = result?.let { textLayout ->
                    val offset = textLayout.getOffsetForPosition(down.position)
                    currentSpans.firstOrNull { span ->
                        offset in (currentDisplay.offsetMapping.originalToTransformed(span.start) - 1)..currentDisplay.offsetMapping.originalToTransformed(span.end) &&
                            textLayout.getBoundingBox(offset).contains(down.position)
                    }
                }
                if (hit != null) {
                    val up = waitForUpOrCancellation(pass = PointerEventPass.Initial)
                    if (up != null && inputActive() && hit in currentSpans && selected == null &&
                        up.uptimeMillis - down.uptimeMillis < viewConfiguration.longPressTimeoutMillis) {
                        up.consume(); selected = hit; reportMetadata(true)
                    }
                }
            }
        }, minLines = minLines, singleLine = false, readOnly = readOnly,
        textStyle = Pocket.type.body.copy(color = Pocket.colors.ink),
        cursorBrush = SolidColor(Pocket.colors.accent), visualTransformation = transformed,
        onTextLayout = { layout = it }, decorationBox = decorationBox)
    selected?.let { ReferenceMetadata(it, anchor, closeMetadata) }
    selectedStash?.let { id -> StashTokenMenu(id, notes.firstOrNull { it.id == id }, null, anchor) { selectedStash = null; reportMetadata(false) } }
}

/** Read-only display for the separate history preview and for a parent SelectionContainer. */
@Composable
internal fun ReferenceText(text: String, spans: List<ReferenceSpan>, modifier: Modifier = Modifier,
    maxLines: Int = Int.MAX_VALUE, color: Color = Pocket.colors.ink) {
    // A message that named a note took the note's words along; they are shown through its token, not as text.
    val carried = remember(text) { StashText.sent(text) }
    @Suppress("NAME_SHADOWING") val text = carried.text
    val notes = LocalStash.current?.store?.notes?.collectAsState()?.value.orEmpty()
    val valid = remember(text, spans) { validReferenceSpans(text, spans) }
    // The title is the one the message was sent with; the phone's note may have been renamed or removed since.
    val stashTitle = { id: Int -> carried.notes[id]?.title?.ifBlank { null } ?: notes.firstOrNull { it.id == id }?.displayTitle }
    val stash = remember(text, valid, notes, carried) {
        StashText.tokens(text, stashTitle).filter { token -> stashTitle(token.id) != null && valid.none { it.start < token.end && token.start < it.end } }
    }
    var selectedStash by remember { mutableStateOf<Int?>(null) }
    val threads = remember(text, valid, stash) {threadTextLinks(text, valid.map {it.start until it.end} + stash.map {it.start until it.end})}
    val binding = LocalThreadLinkBinding.current
    val threadTitle = rememberThreadTitles()
    val clipboard = LocalClipboardManager.current
    val handler = rememberMarkdownLinkHandler(null)
    var selectedThread by remember {mutableStateOf<ThreadTextLink?>(null)}
    var selected by remember { mutableStateOf<ReferenceSpan?>(null) }
    var anchor by remember { mutableStateOf<Rect?>(null) }
    val inputActive by rememberUpdatedState(LocalPocketInputActive.current)
    val openMetadata: (ReferenceSpan) -> Unit = { if (inputActive() && selected == null) selected = it }
    val openThread: (ThreadTextLink) -> Unit = { if (inputActive() && selectedThread == null) selectedThread = it }
    LaunchedEffect(valid) { if (selected !in valid) selected = null }
    LaunchedEffect(threads) {if(selectedThread !in threads) selectedThread=null}
    val annotated = buildAnnotatedString {
        var cursor = 0
        val decorations = (valid.mapIndexed {i, span -> Triple(span.start, span.end, "reference:$i")} +
            stash.mapIndexed {i, token -> Triple(token.start, token.end, "stash:$i")} +
            threads.mapIndexed {i, link -> Triple(link.start, link.end, "thread:$i")}).sortedBy {it.first}
        decorations.forEach { (start, end, tag) ->
            append(text.substring(cursor, start))
            if(tag.startsWith("stash:")) {
                val id = stash[tag.substringAfter(':').toInt()].id
                appendInlineContent(tag," ")
                withLink(LinkAnnotation.Clickable(tag,TextLinkStyles(SpanStyle(color=ReferenceBlue))) {if (inputActive() && selectedStash == null) selectedStash = id}) {
                    append(stashTitle(id) ?: "灵感 #$id")
                }
            }
            else if(tag.startsWith("thread:")) {
                val link = threads[tag.substringAfter(':').toInt()]
                appendInlineContent(tag," ")
                withLink(LinkAnnotation.Clickable(tag,TextLinkStyles(SpanStyle(color=ReferenceBlue))) {openThread(link)}) {
                    append(threadTitle(link))
                }
            }
            else {
                appendInlineContent(tag," ")
                withLink(LinkAnnotation.Clickable(tag,TextLinkStyles(SpanStyle(color=ReferenceBlue))) {openMetadata(valid[tag.substringAfter(':').toInt()])}) {
                    append(valid[tag.substringAfter(':').toInt()].displayName)
                }
            }
            cursor = end
        }
        append(text.substring(cursor))
    }
    val inline = valid.mapIndexed { index, span -> "reference:$index" to InlineTextContent(
        Placeholder(1.em, 1.em, PlaceholderVerticalAlign.TextCenter)) {
        Box(Modifier.fillMaxSize().clickable { openMetadata(span) }, contentAlignment = Alignment.Center) {
            PIcon(referenceIcon(span.reference.string("type")), "查看${span.displayName}", Modifier.fillMaxSize().padding(1.dp), tint = ReferenceBlue)
        }
    } }.toMap()
    val density=LocalDensity.current
    val screenHeight=with(density) {LocalConfiguration.current.screenHeightDp.dp.toPx()}
    val threadInline = threads.mapIndexed {i, link ->
        // Only the icon is a placeholder; title and following prose share one line layout.
        "thread:$i" to InlineTextContent(Placeholder(1.5.em,1.125.em,PlaceholderVerticalAlign.TextCenter)) {
            Box(Modifier.fillMaxSize().clickable {openThread(link)},contentAlignment=Alignment.CenterStart) {
                PIcon(PocketIcons.Link2,"会话链接",Modifier.fillMaxHeight().aspectRatio(1f),tint=ReferenceBlue)
            }
        }
    }.toMap()
    val stashInline = stash.mapIndexed { index, token -> "stash:$index" to InlineTextContent(
        Placeholder(1.em, 1.em, PlaceholderVerticalAlign.TextCenter)) {
        Box(Modifier.fillMaxSize().clickable { if (inputActive() && selectedStash == null) selectedStash = token.id }, contentAlignment = Alignment.Center) {
            PIcon(PocketIcons.Lightbulb, "灵感 #${token.id}", Modifier.fillMaxSize().padding(1.dp), tint = ReferenceBlue)
        }
    } }.toMap()
    PText(annotated, modifier.onGloballyPositioned { anchor = it.boundsInRoot() }, inlineContent = inline + threadInline + stashInline,
        style = Pocket.type.body, color = color, maxLines = maxLines, overflow = TextOverflow.Ellipsis)
    selected?.let { ReferenceMetadata(it, anchor) { selected = null } }
    selectedStash?.let { id -> StashTokenMenu(id, notes.firstOrNull { it.id == id }, carried.notes[id], anchor) { selectedStash = null } }
    selectedThread?.let {link ->
        PocketAnchoredMenu("会话链接", {selectedThread = null}, anchor, widthDp = 288f, below=anchor?.top?.let {it < screenHeight * .45f} ?: true) {
            Column(Modifier.padding(12.dp).testTag("thread-reference-menu")) {
                PText(threadTitle(link), style = Pocket.type.titleSmall,maxLines=2,overflow=TextOverflow.Ellipsis)
                PocketMenuItem("打开会话",PocketIcons.Link2,{selectedThread=null;handler?.invoke(link.url)},Modifier.testTag("thread-reference-open"),enabled=binding?.origin!=null)
                PocketMenuItem("复制链接",PocketIcons.ContentCopy,{clipboard.setText(AnnotatedString(link.url));selectedThread=null},Modifier.testTag("thread-reference-copy"))
            }
        }
    }
}

/** Transcript integration: supply the item's raw native content, never a parsed legacy text identity. */
@Composable
internal fun SentReferenceText(text: String, raw: kotlinx.serialization.json.JsonObject, modifier: Modifier = Modifier) {
    val display = remember(text, raw) { sentReferenceDraft(text, raw) }
    // A hand-over from a preview is shown as a link to the page and the reader's own words, not as what Codex was given.
    val handOver = remember(display.text) { PreviewSent.of(display.text) }
    if (handOver != null) PreviewSentText(handOver, display.spans, modifier)
    else ReferenceText(display.text, display.spans, modifier)
}

/** A note's token, opened: the words it stands for (the phone's note if it is still here, else what the message took along) and the way to the note. */
@Composable
private fun StashTokenMenu(id: Int, note: StashNote?, sent: StashAttached?, anchor: Rect?, onDismiss: () -> Unit) {
    val screenHeight = with(LocalDensity.current) { LocalConfiguration.current.screenHeightDp.dp.toPx() }
    val open = LocalStashOpen.current
    val title = sent?.title?.ifBlank { null } ?: note?.displayTitle ?: "灵感 #$id"
    val body = remember(note, sent) { (sent?.body ?: note?.let { StashText.preview(it.body, skipFirst = it.title.isBlank()) }.orEmpty()).trim() }
    PocketAnchoredMenu("灵感 #$id", onDismiss, anchor, widthDp = 288f, below = anchor != null && anchor.top < screenHeight * .45f) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp).testTag("stash-token-menu"), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PIcon(PocketIcons.Lightbulb, null, Modifier.size(18.dp), tint = ReferenceBlue)
                PText(title, Modifier.weight(1f), style = Pocket.type.titleSmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
                PText("#$id", style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted)
            }
            if (body.isNotBlank() && body != title) PText(body, style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted, maxLines = 6, overflow = TextOverflow.Ellipsis)
            if (note == null) PText("这条灵感已不在这台手机上", style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted)
        }
        if (note != null && open != null) PocketMenuItem("打开灵感", PocketIcons.Lightbulb, { onDismiss(); open(id) }, Modifier.testTag("stash-token-open"))
    }
}

@Composable
private fun ReferenceMetadata(span: ReferenceSpan, anchor: Rect?, onDismiss: () -> Unit) {
    val screenHeight = with(LocalDensity.current) { LocalConfiguration.current.screenHeightDp.dp.toPx() }
    val below = anchor != null && anchor.top < screenHeight * .45f
    PocketAnchoredMenu("引用详情", onDismiss, anchor, widthDp = 288f, below = below) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(16.dp).testTag("reference-metadata"), verticalArrangement = Arrangement.spacedBy(7.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PIcon(referenceIcon(span.reference.string("type")), null, Modifier.size(18.dp), tint = ReferenceBlue)
                PText(span.displayName, style = Pocket.type.titleSmall, color = ReferenceBlue)
            }
            listOf("description", "source", "path").map { span.reference.string(it) }.filter { it.isNotBlank() }.distinct().forEach {
                PText(it, style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted,
                    maxLines = 3, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}
