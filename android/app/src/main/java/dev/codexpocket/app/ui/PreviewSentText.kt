package dev.codexpocket.app.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.InlineTextContent
import androidx.compose.foundation.text.appendInlineContent
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.*
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*

/** Opens a page on the computer from wherever a conversation names one. Null where previews cannot be opened. */
internal val LocalPreviewOpen = staticCompositionLocalOf<((Int, String) -> Unit)?> { null }

/**
 * A hand-over from a preview, in the bubble of the message that carried it: the page as a link, like a skill or a
 * note that a message names, and under it what the reader said of each place. The element, its position and its
 * styles went to Codex with the message; here they are behind the link, for whoever wants to see them.
 */
@Composable
internal fun PreviewSentText(sent: PreviewSent, spans: List<ReferenceSpan>, modifier: Modifier = Modifier) {
    val c = Pocket.colors
    var open by remember { mutableStateOf(false) }
    var anchor by remember { mutableStateOf<Rect?>(null) }
    val inputActive by rememberUpdatedState(LocalPocketInputActive.current)
    val show: () -> Unit = { if (inputActive() && !open) open = true }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (sent.before.isNotBlank()) ReferenceText(sent.before, spans.filter { it.end <= sent.before.length })
        val link = buildAnnotatedString {
            appendInlineContent("preview", " ")
            withLink(LinkAnnotation.Clickable("preview", TextLinkStyles(SpanStyle(color = ReferenceBlue))) { show() }) { append(sent.address) }
            withStyle(SpanStyle(color = c.inkMuted)) { append(" · "); append(sent.count) }
        }
        PText(link, Modifier.onGloballyPositioned { anchor = it.boundsInRoot() }.testTag("preview-sent-link"), style = Pocket.type.body,
            inlineContent = mapOf("preview" to InlineTextContent(Placeholder(1.3.em, 1.em, PlaceholderVerticalAlign.TextCenter)) {
                Box(Modifier.fillMaxSize().clickable(onClick = show), contentAlignment = Alignment.CenterStart) {
                    PIcon(PocketIcons.Globe, "预览的页面", Modifier.fillMaxHeight().aspectRatio(1f).padding(1.dp), tint = ReferenceBlue)
                }
            }))
        // What the page complained of is the page's words, not the reader's: it stays behind the link.
        if (sent.kind != PreviewSent.Kind.Problems) sent.entries.forEach { entry ->
            PText("${entry.mark} ${entry.text}", style = Pocket.type.body, color = c.ink)
        }
        if (sent.after.isNotBlank()) ReferenceText(sent.after, spans.filter { it.start >= sent.afterStart }
            .map { it.copy(start = it.start - sent.afterStart, end = it.end - sent.afterStart) })
    }
    if (open) PreviewSentMenu(sent, anchor) { open = false }
}

/** The link, opened: everything that went to Codex about each place, and the way back to the page. */
@Composable
private fun PreviewSentMenu(sent: PreviewSent, anchor: Rect?, onDismiss: () -> Unit) {
    val c = Pocket.colors
    val screenHeight = with(LocalDensity.current) { LocalConfiguration.current.screenHeightDp.dp.toPx() }
    val openPreview = LocalPreviewOpen.current
    PocketAnchoredMenu("预览的页面", onDismiss, anchor, widthDp = 312f, below = anchor != null && anchor.top < screenHeight * .45f) {
        Column(Modifier.fillMaxWidth().weight(1f, fill = false).heightIn(max = 340.dp).verticalScroll(rememberScrollState())
            .padding(horizontal = 12.dp, vertical = 10.dp).testTag("preview-sent-menu"), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PIcon(PocketIcons.Globe, null, Modifier.size(18.dp), tint = ReferenceBlue)
                PText(sent.address, Modifier.weight(1f), style = Pocket.type.titleSmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            PText(listOf(sent.viewport, sent.count).filter(String::isNotBlank).joinToString(" · "), style = Pocket.type.labelSmall, color = c.inkMuted)
            sent.entries.forEach { entry ->
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    PText("${entry.mark} ${entry.text}", style = Pocket.type.bodySmall, maxLines = 4, overflow = TextOverflow.Ellipsis)
                    entry.details.forEach { detail ->
                        PText(detail, fontFamily = FontFamily.Monospace, style = Pocket.type.caption, color = c.inkMuted, maxLines = 4, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
            PText("这些随消息一起交给了 $conversationAgent。", style = Pocket.type.labelSmall, color = c.inkFaint)
        }
        if (openPreview != null) PocketMenuItem("打开这个页面", PocketIcons.Globe, { onDismiss(); openPreview(sent.port, sent.path) }, Modifier.testTag("preview-sent-open"))
    }
}
