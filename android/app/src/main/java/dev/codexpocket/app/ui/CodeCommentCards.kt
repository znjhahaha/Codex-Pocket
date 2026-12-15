package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.CodeComment
import dev.codexpocket.app.data.CodeCommentPart
import dev.codexpocket.app.data.CodeComments
import dev.codexpocket.app.ui.kit.*

/** Only a chat with an authorized workspace reader supplies this; it never opens a URI. */
internal val LocalCodeCommentFileOpen = staticCompositionLocalOf<((String) -> Unit)?> { null }

private const val VisibleComments = 3

@Composable
internal fun CodeCommentGroup(comments: List<CodeComment>) {
    val c = Pocket.colors
    val names = remember(comments) { CodeComments.fileLabels(comments) }
    var showAll by rememberSaveable { mutableStateOf(false) }
    val remaining = comments.size - VisibleComments
    PCard(Modifier.fillMaxWidth().testTag("code-comment-group"), color = c.surface,
        border = BorderStroke(1.dp, c.line), spacing = 0.dp, padding = PaddingValues(0.dp)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 9.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
            PIcon(PocketIcons.ChatBubbleOutline, null, Modifier.size(16.dp), tint = c.inkMuted)
            PText("${comments.size} 条评论", style = Pocket.type.label)
        }
        comments.take(VisibleComments).forEachIndexed { i, comment -> key(i, comment.file, comment.start, comment.title) {
            PDivider()
            CodeCommentRow(comment, names[i])
        } }
        if (remaining > 0) {
            PExpand(showAll) {
                Column(Modifier.fillMaxWidth()) {
                    for (i in VisibleComments until comments.size) {
                        val comment = comments[i]
                        key(i, comment.file, comment.start, comment.title) {
                            PDivider()
                            CodeCommentRow(comment, names[i])
                        }
                    }
                }
            }
            PDivider()
            PTextAction({ showAll = !showAll }, Modifier.padding(horizontal = 4.dp).testTag("code-comment-more")
                .semantics { stateDescription = tr(if (showAll) "已展开" else "已收起") },
                tint = c.solid, contentPadding = PaddingValues(horizontal = 8.dp, vertical = 6.dp)) {
                PText(if (showAll) "收起评论" else "再显示 $remaining 条评论", Modifier.padding(end = 6.dp), style = Pocket.type.labelSmall)
                ActivityExpansionIcon(showAll)
            }
        }
    }
}

@Composable
private fun CodeCommentRow(comment: CodeComment, fileLabel: String) {
    val c = Pocket.colors
    val open = LocalCodeCommentFileOpen.current?.takeUnless { "://" in comment.file }
    var expanded by rememberSaveable { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth().heightIn(min = PocketSpace.touch).clickable(role = Role.Button) { expanded = !expanded }
            .semantics { stateDescription = tr(if (expanded) "评论已展开" else "评论已收起") }
            .testTag("code-comment-toggle").padding(horizontal = 12.dp, vertical = 7.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            comment.priority?.let { priority ->
                PBadge("P$priority", tone = when (priority) {
                    0, 1 -> PTone.Danger
                    2 -> PTone.Warning
                    else -> PTone.Neutral
                })
            }
            PText(comment.title, Modifier.weight(1f), style = Pocket.type.label, translate = false)
            ActivityExpansionIcon(expanded)
        }
        Row(Modifier.fillMaxWidth().testTag("code-comment-file").then(if (open == null) Modifier else
            Modifier.heightIn(min = PocketSpace.touch).clickable(role = Role.Button, onClickLabel = tr("查看源文件")) { open(comment.file) })
            .padding(start = 12.dp, end = 12.dp, bottom = 7.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
            val ink = if (open == null) c.inkMuted else c.solid
            PIcon(PocketIcons.Description, null, Modifier.size(14.dp), tint = ink)
            Column(Modifier.weight(1f, fill = false)) {
                // Spend the scarce width on the basename. Elide the disambiguating parent before the file name.
                PText(fileLabel.substringAfterLast('/'), style = Pocket.type.labelSmall, color = ink, translate = false,
                    maxLines = 2, overflow = TextOverflow.Ellipsis)
                fileLabel.substringBeforeLast('/', "").takeIf(String::isNotEmpty)?.let { folder ->
                    PText(folder, style = Pocket.type.caption, color = c.inkMuted, maxLines = 1, overflow = TextOverflow.MiddleEllipsis, translate = false)
                }
            }
            comment.lines?.let { PText(it, style = Pocket.type.caption, color = c.inkMuted, softWrap = false, maxLines = 1) }
        }
        PExpand(expanded) {
            // The body can quote another directive. It is selectable prose, never another comment parser.
            SelectionContainer(Modifier.fillMaxWidth().padding(start = 12.dp, end = 12.dp, bottom = 12.dp)) {
                PText(comment.body, Modifier.fillMaxWidth().testTag("code-comment-body"), style = Pocket.type.bodySmall, translate = false)
            }
        }
    }
}

/** The same cards in tool output without turning a shell log or native plain text into Markdown. */
@Composable
internal fun CodeCommentPlainText(text: String, prose: @Composable (String) -> Unit) {
    val parts = remember(text) { CodeComments.split(text) }
    if (parts == null) prose(text)
    else CodeCommentPlainText(parts, prose)
}

@Composable
internal fun CodeCommentPlainText(parts: List<CodeCommentPart>, prose: @Composable (String) -> Unit) {
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        parts.forEachIndexed { index, part -> key(index) {
            when (part) {
                is CodeCommentPart.Prose -> prose(part.text.trim('\r', '\n'))
                is CodeCommentPart.Group -> CodeCommentGroup(part.comments)
            }
        } }
    }
}
