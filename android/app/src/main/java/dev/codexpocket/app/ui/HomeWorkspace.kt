package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.animation.core.Animatable
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import kotlinx.coroutines.launch
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.R

private const val HomeAllProjects = "all-projects"

/** A stable horizontal project selector; every conversation remains in the vertical list. */
@Composable
internal fun HomeProjectChips(projects: List<HomeProject>, selected: HomeProject?, onSelect: (HomeProject?) -> Unit, onProjects: () -> Unit) {
    val motion = rememberPocketMotion()
    val list = rememberLazyListState()
    val fill = Pocket.colors.fillStrong
    // One pill marks the choice and slides from the project left to the one chosen. Each chip on screen says where its
    // pill would be (in the row's own coordinates); the move is from where the old one was at the moment of choosing,
    // carried along if the row is scrolled meanwhile.
    val pills = remember { mutableStateMapOf<String, Rect>() }
    var row by remember { mutableStateOf<LayoutCoordinates?>(null) }
    val chosen = selected?.id ?: HomeAllProjects
    var shown by remember { mutableStateOf(chosen) }
    var from by remember { mutableStateOf<Rect?>(null) }
    var anchor by remember { mutableStateOf<Rect?>(null) }
    val travel = remember { Animatable(1f) }
    LaunchedEffect(chosen) {
        if (chosen == shown) return@LaunchedEffect
        from = pills[shown]; anchor = pills[chosen]; shown = chosen
        // A project chosen from the sheet may be off the row: it is brought in, and its pill is simply there.
        val index = if (selected == null) 0 else projects.indexOfFirst { it.id == chosen } + 1
        if (index >= 0 && list.layoutInfo.visibleItemsInfo.none { it.index == index && it.offset >= 0 && it.offset + it.size <= list.layoutInfo.viewportEndOffset })
            launch { runCatching { if (motion) list.animateScrollToItem(index) else list.scrollToItem(index) } }
        if (from == null || anchor == null || !motion) { travel.snapTo(1f); return@LaunchedEffect }
        travel.snapTo(0f)
        travel.animateTo(1f, PocketMotion.morph())
    }
    Row(Modifier.fillMaxWidth().padding(end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        LazyRow(Modifier.weight(1f).selectableGroup().testTag("home-project-chips").onGloballyPositioned { row = it }
            .drawBehind {
                val target = pills[shown] ?: return@drawBehind
                val start = from?.let { old -> anchor?.let { old.translate(target.left - it.left, 0f) } }
                val amount = travel.value
                val pill = if (start == null || (amount >= 1f && !travel.isRunning)) target else Rect(
                    start.left + (target.left - start.left) * amount, start.top + (target.top - start.top) * amount,
                    start.right + (target.right - start.right) * amount, start.bottom + (target.bottom - start.bottom) * amount)
                clipRect { drawRoundRect(fill, pill.topLeft, pill.size, CornerRadius(pill.height / 2)) }
            }, state = list,
            contentPadding = PaddingValues(start = 20.dp, end = 6.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            fun Modifier.pill(id: String) = onGloballyPositioned { at -> row?.takeIf { it.isAttached }?.let { pills[id] = it.localBoundingBoxOf(at) } }
            item(key = "all") {
                DisposableEffect(Unit) { onDispose { pills.remove(HomeAllProjects) } }
                HomeProjectChip(stringResource(R.string.all_projects), selected == null, { onSelect(null) },
                    Modifier.testTag("home-project-all"), stringResource(R.string.all_projects), Modifier.pill(HomeAllProjects)) }
            items(projects, key = { it.id }) { project ->
                DisposableEffect(project.id) { onDispose { pills.remove(project.id) } }
                val title = if (project.cwd.isBlank()) tr(project.title) else project.title
                HomeProjectChip(title, selected == project, { onSelect(project) }, Modifier.testTag("home-project-${project.id}"),
                    listOf(title, project.cwd, project.computerId).filter(String::isNotBlank).joinToString(dev.codexpocket.app.trMark("，")), Modifier.pill(project.id))
            }
        }
        HomeIconAction(PocketIcons.FolderOpen, stringResource(R.string.v03_home_choose_project), onProjects, Modifier.testTag("home-project-filter"))
    }
}

/**
 * Whose conversations the list shows. Each agent with conversations here has its mark; the chosen one sits in its
 * well, in its colour, and choosing it again shows everyone's again.
 */
@Composable
internal fun HomeAgentFilter(agents: List<Pair<String, String>>, chosen: String?, onChoose: (String?) -> Unit) {
    Row(Modifier.selectableGroup().testTag("home-agent-filter"), verticalAlignment = Alignment.CenterVertically) {
        agents.forEach { (id, name) -> key(id) {
            val selected = chosen == id
            Box(Modifier.size(40.dp).clip(CircleShape).pocketSelectable(selected, role = Role.Tab, pressedScale = .9f) { onChoose(if (selected) null else id) }
                .semantics { contentDescription = tr("只看 $name 的对话") }.testTag("home-agent:$id"), contentAlignment = Alignment.Center) {
                PAgentWell(id, selected, size = 30.dp)
            }
        } }
    }
}

@Composable
private fun HomeProjectChip(title: String, selected: Boolean, onClick: () -> Unit, modifier: Modifier, description: String, pill: Modifier = Modifier) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val focused by interaction.collectIsFocusedAsState()
    // The chosen chip's fill is the row's sliding pill; a chip only answers the finger itself.
    val background by animateColorAsState(when {
        (pressed || focused) && !selected -> Pocket.colors.sunken
        else -> Pocket.colors.bg.copy(alpha = 0f)
    }, tween(pocketMotionMillis(180)), label = "home-project-selection")
    val ink by animateColorAsState(if (selected) Pocket.colors.ink else Pocket.colors.inkMuted, tween(pocketMotionMillis(180)), label = "home-project-ink")
    val scale by animateFloatAsState(if (pressed) .95f else 1f, pocketPressSpring(), label = "home-project-press")
    // 44dp touch target around a 34dp pill, so the chip row reads as a light filter, not a second header.
    Box(modifier.heightIn(min = 44.dp).widthIn(min = 56.dp, max = 168.dp)
        .selectable(selected, interactionSource = interaction, indication = null, role = Role.Tab, onClick = onClick)
        .semantics { contentDescription = description }, contentAlignment = Alignment.Center) {
        PText(title, Modifier.graphicsLayer { scaleX = scale; scaleY = scale }.then(pill).clip(PocketOval).background(background).padding(horizontal = 14.dp, vertical = 7.dp),
            style = Pocket.type.label, fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
            color = ink, translate = false,
            maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
internal fun HomeLibraryHeader(archived: Boolean, onArchived: (Boolean) -> Unit, count: Int, searching: Boolean = false, onSearch: (() -> Unit)? = null,
    agents: List<Pair<String, String>> = emptyList(), agent: String? = null, onAgent: (String?) -> Unit = {}) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.selectableGroup(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            HomeScopeTab(stringResource(R.string.v02_recent), !archived, { onArchived(false) }, Modifier.testTag("home-filter-all"), toward = 1f)
            HomeScopeTab(stringResource(R.string.archived), archived, { onArchived(true) }, Modifier.testTag("home-filter-archive"), toward = 0f)
        }
        if (agents.size > 1) HomeAgentFilter(agents, agent, onAgent)
        Box(Modifier.weight(1f), contentAlignment = Alignment.CenterEnd) {
            PSwapText(stringResource(R.string.v05_home_count, count), style = Pocket.type.labelSmall,
                color = Pocket.colors.inkMuted.copy(alpha = .7f), contentAlignment = Alignment.CenterEnd)
        }
        if (onSearch != null) HomeIconAction(if (searching) PocketIcons.Close else PocketIcons.Search,
            stringResource(if (searching) R.string.v03_home_hide_search else R.string.v03_home_search), onSearch)
    }
}
