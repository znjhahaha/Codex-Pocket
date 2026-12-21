package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.InputMode
import androidx.compose.ui.platform.LocalInputModeManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.R
import dev.codexpocket.app.data.*

/** What the home list needs of a computer that can search what was said: null where it cannot. */
@Immutable
internal class HomeContentSearch(val state: ContentSearchState, val search: (String, Boolean) -> Unit, val more: () -> Unit,
    val open: (ContentMatch, ContentHit) -> Unit)

/** The conversations of the second group: what the computer found for the words in the field, under the page's own filters. */
internal fun homeContentMatches(state: ContentSearchState?, search: String, archived: Boolean, computerId: String,
    runtimeFilter: String?, project: HomeProject?): List<ContentMatch> {
    val query = search.trim()
    if (state == null || query.codePointCount(0, query.length) < ContentSearch.MIN_CHARACTERS || state.query != query || state.archived != archived) return emptyList()
    return state.matches.filter {
        (computerId.isBlank() || it.key.computerId == computerId) && (runtimeFilter == null || it.runtimeId == runtimeFilter) &&
            (project == null || (it.key.computerId == project.computerId && homeFolder(it.cwd) == project.folder))
    }
}

/** The line under a title: the project, then the words around the match with the match itself in the page's ink. */
internal fun homeContentLine(project: String, hit: ContentHit, ink: Color): AnnotatedString = buildAnnotatedString {
    if (project.isNotBlank()) append("$project · ")
    val start = hit.start.coerceIn(0, hit.snippet.length)
    val end = hit.end.coerceIn(start, hit.snippet.length)
    append(hit.snippet.substring(0, start))
    withStyle(SpanStyle(color = ink, fontWeight = FontWeight.SemiBold)) { append(hit.snippet.substring(start, end)) }
    append(hit.snippet.substring(end))
}

/** The second group's label, in the manner of the sections above it; its mark turns while the computer is still reading. */
@Composable
internal fun HomeContentHeader(count: Int, loading: Boolean, modifier: Modifier = Modifier) {
    val c = Pocket.colors
    Row(modifier.padding(horizontal = 10.dp).fillMaxWidth().heightIn(min = 44.dp).padding(top = 6.dp).testTag("home-group-content")
        .semantics { heading(); stateDescription = tr(if (loading) "正在搜索对话内容" else "$count 个会话") }
        .padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        PIcon(PocketIcons.Search, null, Modifier.size(15.dp), tint = c.inkMuted)
        PText("内容匹配", style = Pocket.type.label, fontWeight = FontWeight.SemiBold, color = c.inkMuted, maxLines = 1)
        PText(count.toString(), Modifier.weight(1f), color = c.inkMuted.copy(alpha = .7f), style = Pocket.type.labelSmall)
        if (loading) PSpinner(Modifier.size(13.dp).testTag("home-content-loading"), stroke = 1.6.dp, color = c.inkMuted)
    }
}

/** A conversation in which something said matches: its title and time, then its project and the words found. */
@Composable
internal fun ContentHomeRow(match: ContentMatch, onOpen: (ContentHit) -> Unit, modifier: Modifier = Modifier) {
    val hit = match.hits.firstOrNull() ?: return
    val c = Pocket.colors
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val focused by interaction.collectIsFocusedAsState()
    val keyboardFocused = focused && LocalInputModeManager.current.inputMode == InputMode.Keyboard
    val scale by animateFloatAsState(if (pressed) .985f else 1f, pocketPressSpring(), label = "home-content-scale")
    val title = match.title.ifBlank { stringResource(R.string.untitled_chat) }
    val relative = remember(match.updatedAt) { homeRelativeTime(homeUpdatedAtMillis(match.updatedAt), System.currentTimeMillis()).orEmpty() }
    val line = remember(match.cwd, hit, c.ink) { homeContentLine(projectName(match.cwd), hit, c.ink) }
    val more = match.hitCount - 1
    Column(modifier.fillMaxWidth().padding(horizontal = 10.dp)) {
        Column(Modifier.fillMaxWidth().heightIn(min = 64.dp).graphicsLayer { scaleX = scale; scaleY = scale }
            .clip(RoundedCornerShape(16.dp)).background(if (pressed || keyboardFocused) c.sunken else Color.Transparent)
            .clickable(interactionSource = interaction, indication = null, role = Role.Button) { onOpen(hit) }
            .testTag("home-content-${match.key.encoded}").padding(horizontal = 12.dp, vertical = 10.dp), verticalArrangement = Arrangement.Center) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                // Found in another agent's conversation: it says whose, as its row in the list does.
                if (match.agent != dev.codexpocket.app.data.CodexAgent) PAgentTag(match.agent, dev.codexpocket.app.data.agentDisplayName(match.agent),
                    Modifier.testTag("home-content-agent-${match.key.encoded}"))
                PText(title, Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis, style = Pocket.type.body,
                    fontWeight = FontWeight.Medium, translate = false)
                if (more > 0) PText("+$more", Modifier.clip(PocketRadii.capsule).background(c.fillStrong).padding(horizontal = 7.dp, vertical = 1.dp)
                    .testTag("home-content-count-${match.key.encoded}").semantics { contentDescription = tr("另有 $more 条消息匹配") },
                    style = Pocket.type.labelSmall, color = c.inkMuted, maxLines = 1, translate = false)
                if (relative.isNotBlank()) PText(relative, maxLines = 1, style = Pocket.type.labelSmall, color = c.inkMuted)
            }
            PText(line, Modifier.padding(top = 3.dp).testTag("home-content-snippet-${match.key.encoded}"), maxLines = 2,
                overflow = TextOverflow.Ellipsis, style = Pocket.type.body, color = c.inkMuted)
        }
    }
}

/** The foot of the second group: the computer stopped before it had read everything, or has another page. */
@Composable
internal fun HomeContentMore(truncated: Boolean, loading: Boolean, onMore: () -> Unit, modifier: Modifier = Modifier) {
    Row(modifier.fillMaxWidth().padding(start = 10.dp, end = 10.dp, bottom = 2.dp), verticalAlignment = Alignment.CenterVertically) {
        PTextAction(if (truncated) "搜索不完整，继续搜索" else "显示更多", onMore, Modifier.testTag("home-content-continue"),
            enabled = !loading, tint = Pocket.colors.inkMuted, leading = if (truncated) PocketIcons.Search else PocketIcons.ExpandMore)
    }
}
