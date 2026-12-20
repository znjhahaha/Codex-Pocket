@file:OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.toggleableState
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.R
import dev.codexpocket.app.data.*
import dev.codexpocket.wire.ExecutionTargetKind

/** Root coordinates, already reduced by system/IME insets. Never overlaps the input capsule. */
internal fun modelMenuBounds(viewport: Rect, anchor: Rect?, density: Float, widthDp: Float = 300f, alignStart: Boolean = false, below: Boolean = false): Rect {
    val width = minOf(widthDp * density, viewport.width).coerceAtLeast(0f)
    if (below) {
        // Toolbar menus drop down from their button, like a UIMenu from a navigation bar item.
        val top = maxOf(viewport.top, (anchor?.bottom ?: viewport.top) + 6f * density).coerceAtMost(viewport.bottom)
        val right = (anchor?.right ?: viewport.right).coerceIn(viewport.left + width, viewport.right)
        return Rect(right - width, top, right, minOf(viewport.bottom, top + viewport.height * .65f))
    }
    val bottom = minOf(viewport.bottom, (anchor?.top ?: viewport.bottom) - 8f * density).coerceAtLeast(viewport.top)
    val height = minOf(viewport.height * .55f, bottom - viewport.top).coerceAtLeast(0f)
    if (alignStart) {
        val left = (anchor?.left ?: viewport.left).coerceIn(viewport.left, viewport.right - width)
        return Rect(left, bottom - height, left + width, bottom)
    }
    val right = (anchor?.right ?: viewport.right).coerceIn(viewport.left + width, viewport.right)
    return Rect(right - width, bottom - height, right, bottom)
}

internal fun NativeModel.matchesModelQuery(query: String): Boolean = query.trim().let { q ->
    q.isEmpty() || name.contains(q, true) || model.contains(q, true) || id.contains(q, true)
}
internal fun NativeModel.selectionEffort(current: String?): String? = current?.takeIf(::supportsEffort)
internal fun nativeComposerControlsEnabled(s: PocketState, method: String): Boolean =
    s.paired && s.activeRuntime?.online == true && s.selected != null && canMutate(s, method) && s.timeline.activeTurn == null

/** Kept for source compatibility with existing catalog fixtures; search is now always available. */
internal const val MODEL_SEARCH_THRESHOLD = 6

/** Root-owned anchor binding so ChatScreen callers keep compiling. */
internal data class ComposerMenuBinding(
    val expanded: Boolean = false,
    val onAnchor: (Rect) -> Unit = {},
)
internal val LocalComposerMenuBinding = staticCompositionLocalOf { ComposerMenuBinding() }

/** Catalog-only radio pills. FlowRow wraps on narrow screens and at large font sizes. */
@Composable
internal fun PocketEffortSelector(efforts: List<String>, effort: String?, enabled: Boolean, onEffort: (String?) -> Unit, selectionKnown: Boolean = true) {
    val context = LocalContext.current
    val choices = remember(efforts) { supportedEffortChoices(efforts) }
    if (choices.isEmpty()) return
    FlowRow(Modifier.fillMaxWidth().selectableGroup().testTag("composer-effort")
        .semantics { contentDescription = tr(context.getString(R.string.reasoning)) },
        horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        choices.forEach { value ->
            EffortPill(if (value == null) context.getString(R.string.default_effort) else context.effortLabel(value),
                selectionKnown && effort == value, enabled, Modifier.testTag("effort-${value ?: "default"}")) { onEffort(value) }
        }
    }
}

@Composable
private fun EffortPill(label: String, selected: Boolean, enabled: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val c = Pocket.colors
    val interaction = remember { MutableInteractionSource() }
    Box(modifier.heightIn(min = 48.dp).pocketPressScale(interaction, .96f)
        .clip(PocketCapsule).background(if (selected) effortAccent().copy(alpha = .15f) else c.fillStrong)
        .border(1.dp, if (selected) effortAccent() else c.line.copy(alpha = .5f), PocketCapsule)
        .pocketSelectable(selected, enabled, Role.RadioButton, interaction, pressedScale = 1f, highlight = true, haptic = null, onClick = onClick)
        .padding(horizontal = 12.dp, vertical = 8.dp), contentAlignment = Alignment.Center) {
        PText(label, style = Pocket.type.label,
            color = if (!enabled) c.inkMuted else if (selected) effortAccent() else c.ink)
    }
}

@Composable
private fun EffortRow(label: String, selected: Boolean, enabled: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val c = Pocket.colors
    Row(modifier.fillMaxWidth().heightIn(min = 44.dp).clip(RoundedCornerShape(14.dp))
        .pocketSelectable(selected, enabled, Role.RadioButton, pressedScale = .985f, highlight = true, haptic = null, onClick = onClick)
        .padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        PText(label, Modifier.weight(1f), style = Pocket.type.body, color = if (enabled) c.ink else c.inkMuted)
        if (selected) PIcon(PocketIcons.Check, null, Modifier.size(17.dp), tint = c.ink)
    }
}

/** Codex's effort accent: the one colored element of the model popover. */
@Composable
internal fun effortAccent(): Color = if (Pocket.colors.bg.luminance() < .5f) Color(0xFF6AA2F8) else Color(0xFF4F8EF7)

internal data class ModelFamily(val name: String, val models: List<Pair<NativeModel, String>>)

/**
 * "GPT-6-Astra（anyL）" and "GPT-6-Astra（aggit）" share a family; rows then show only the variant.
 * A family of one keeps its full name and no heading. Catalog order is kept.
 */
internal fun modelFamilies(models: List<NativeModel>): List<ModelFamily> {
    fun split(model: NativeModel): Pair<String, String> {
        val name = model.name.ifBlank { model.model }.trim()
        val open = name.indexOfFirst { it == '(' || it == '（' }
        if (open <= 0 || !(name.endsWith(')') || name.endsWith('）'))) return name to ""
        return name.substring(0, open).trim() to name.substring(open + 1, name.length - 1).trim()
    }
    val parts = models.map { it to split(it) }
    return parts.groupBy { it.second.first }.map { (family, members) ->
        if (members.size == 1) ModelFamily(family, listOf(members[0].first to members[0].first.name.ifBlank { members[0].first.model }))
        else ModelFamily(family, members.map { (model, split) -> model to split.second.ifBlank { "默认" } })
    }
}

@Composable
private fun ModelRow(label: String, model: NativeModel, selected: Boolean, onClick: () -> Unit) {
    val c = Pocket.colors
    val motion = PocketMotion.state<Float>().orSnap(rememberPocketMotion())
    // Codex lists models as plain lines with a trailing check; only a press tints the row.
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag("model-row-${model.id}")
        .clip(RoundedCornerShape(14.dp))
        .pocketSelectable(selected, role = Role.RadioButton, pressedScale = .97f, highlight = true, haptic = null, onClick = onClick)
        .padding(start = 14.dp, end = 12.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Column(Modifier.weight(1f)) {
            // A model's name is its maker's, Codex's or another agent's, and is shown as given.
            PText(label, style = Pocket.type.body, color = c.ink, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
            // Full native identifiers distinguish providers even when display names are identical.
            val identifier = model.model.takeIf { it != label } ?: model.id.takeIf { it != label }
            if (identifier != null) PText(identifier, style = Pocket.type.caption, color = c.inkMuted,
                maxLines = 2, overflow = TextOverflow.Ellipsis, translate = false)
        }
        if (model.images) PIcon(PocketIcons.Image, "支持图片", Modifier.size(15.dp), tint = c.inkMuted)
        androidx.compose.animation.AnimatedVisibility(selected, enter = androidx.compose.animation.scaleIn(motion) + androidx.compose.animation.fadeIn(motion),
            exit = androidx.compose.animation.scaleOut(motion) + androidx.compose.animation.fadeOut(motion)) {
            PIcon(PocketIcons.Check, null, Modifier.size(17.dp), tint = c.ink)
        }
    }
}

/**
 * Models come first. Effort changes keep this surface mounted; only a model invokes the closing callback.
 */
@Composable
internal fun ModelSheet(s: PocketState, onSelect: (NativeModel, String?) -> Unit, onMode: (String?) -> Unit, onRetry: () -> Unit = {},
    onEffort: ((NativeModel, String?) -> Unit)? = null, onFast: ((Boolean) -> Unit)? = null) {
    val ready = s.models.isNotEmpty()
    val model = remember(s.models, s.model, ready) {
        if (ready && s.model != null) modelMenuSelection(s.models, s.model, NativeModel::model, NativeModel::isDefault) else null
    }
    val scroll = rememberScrollState()
    var browseModels by rememberSaveable(s.selected?.key?.encoded) { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().verticalScroll(scroll).testTag("model-sheet")) {
        if (model != null && !browseModels) EffortCard(s, model, onEffort, onFast) { browseModels = true }
        else {
            if (model != null) PocketMenuItem("返回强度", PocketIcons.ChevronLeft, { browseModels = false })
            ModelsPage(s, onSelect, onRetry, model, onFast)
        }
        ModeToggles(s, onMode)
    }
}

/** Null is Default. An unsupported explicit effort has no selected pill. */
@Composable
private fun EffortCard(s: PocketState, model: NativeModel, onEffort: ((NativeModel, String?) -> Unit)?, onFast: ((Boolean) -> Unit)?, onModels: () -> Unit) {
    val context = LocalContext.current
    val c = Pocket.colors
    val explicitEffort = s.effort
    val choices = model.effortChoices()
    val effective = explicitEffort ?: model.defaultEffort.takeIf { s.nativeSettings.effort.known && it in choices }
    val selectionKnown = effective != null && effective in choices
    val shown = when {
        explicitEffort != null && explicitEffort !in choices -> "当前：$explicitEffort"
        effective == PersistentEffort -> context.effortLabel(effective)
        effective != null -> effective
        else -> "请选择强度"
    }
    Column(Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 6.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Box(Modifier.fillMaxWidth()) {
        EffortCardHead(if(model.efforts.isEmpty()) "模型" else shown, model.name.ifBlank { model.model }, if (onFast != null) 40.dp else 0.dp,
            persistent = selectionKnown && effective == PersistentEffort, onModels = onModels)
        if (onFast != null) Box(Modifier.align(Alignment.TopEnd)) { FastLightning(s, onFast) }
        }
        EffortTrack(choices, effective, selectionKnown, onEffort != null && effortEnabled(s), shown) { value ->
            onEffort?.invoke(model, value)
        }
    }
}

/** The head of the effort card: the effort in the one colour of the popover, over the model's name, which opens the catalogue. */
@Composable
private fun EffortCardHead(title: String, name: String, inset: androidx.compose.ui.unit.Dp, persistent: Boolean = false, onModels: () -> Unit) {
    val c = Pocket.colors
    Column(Modifier.fillMaxWidth().padding(horizontal = inset).heightIn(min = 48.dp).clip(PocketCapsule).pocketPressable(role = null, onClick = onModels)
        .testTag("model-picker-open").padding(vertical = 4.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        PText(title, Modifier.testTag("effort-title"), style = Pocket.type.label, color = if (persistent) c.persistentInk else effortAccent())
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
            PText(name, Modifier.weight(1f, fill = false), style = Pocket.type.labelSmall,
                color = c.inkMuted, maxLines = 2, overflow = TextOverflow.Ellipsis, translate = false)
            PIcon(PocketIcons.ChevronRight, null, Modifier.size(14.dp), tint = c.inkMuted)
        }
    }
}

/**
 * The conversation's popover for a choice that is not the conversation's own (which model looks a previewed page
 * over): the same card, track and catalogue, without the switches that belong to a turn. [efforts] are the ones
 * whoever takes the choice understands; [effort] null draws no thumb, because nothing was chosen. [leading] is the
 * row above the catalogue for "none of these"; it is handed what closes the catalogue again.
 */
@Composable
internal fun ModelChoiceMenu(models: List<NativeModel>, model: NativeModel?, effort: String?, efforts: List<String>, effortEnabled: Boolean,
    onSelect: (NativeModel) -> Unit, onEffort: (String?) -> Unit, modifier: Modifier = Modifier, leading: (@Composable (done: () -> Unit) -> Unit)? = null) {
    val context = LocalContext.current
    val c = Pocket.colors
    var browse by rememberSaveable { mutableStateOf(false) }
    var query by rememberSaveable { mutableStateOf("") }
    val list = rememberLazyListState()
    LaunchedEffect(query) { list.scrollToItem(0) }
    Column(modifier.fillMaxWidth().verticalScroll(rememberScrollState())) {
        if (model != null && !browse) {
            val choices = remember(model, efforts) { supportedEffortChoices(model.efforts).filter { it in efforts } }
            val chosen = effort?.takeIf { it in choices }
            val title = chosen?.let(context::effortLabel) ?: "默认强度"
            Column(Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 6.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                EffortCardHead(if (choices.isEmpty()) "模型" else title, model.name.ifBlank { model.model }, 0.dp) { browse = true }
                EffortTrack(choices, chosen, chosen != null, effortEnabled, title) { onEffort(it) }
            }
        } else {
            if (model != null) PocketMenuItem("返回强度", PocketIcons.ChevronLeft, { browse = false })
            Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                PText("选择模型", Modifier.weight(1f), style = Pocket.type.label, color = c.inkMuted)
            }
            ModelCatalogChoices(models, model?.model, query, { query = it }, list, onSelect = { onSelect(it); browse = false },
                leading = leading?.let { row -> { row { browse = false } } })
        }
    }
}

@Composable
private fun ModeToggles(s: PocketState, onMode: (String?) -> Unit) {
    val c = Pocket.colors
    val plan = s.modes.firstOrNull { it.mode == "plan" }.takeIf { s.supports("collaborationMode/list") }
    if (plan == null) return
    PDivider(Modifier.padding(horizontal = 10.dp, vertical = 2.dp), color = c.line.copy(alpha = .5f))
    if (plan != null) {
        val enabled = nativeComposerControlsEnabled(s, "collaborationMode/list")
        ModeRow("Plan 模式", PocketIcons.Checklist, s.mode == "plan", enabled, Modifier.testTag("composer-plan")) { onMode(if (s.mode == "plan") null else "plan") }
    }
}

internal fun fastUnavailableReason(s: PocketState): String? = when {
    s.selected?.key in s.fastPending -> "正在切换 Fast"
    s.selected == null || s.selected.isSubagent || s.selected.archived -> "此会话仅供阅读"
    !s.paired || !s.online || s.activeRuntime?.online != true -> "连接电脑后可切换 Fast"
    !s.supports("thread/settings/update") -> "当前运行时不支持 Fast"
    !s.accessAllowsSending() -> "请先确认会话归属"
    s.fastCapabilityFailure() != null -> s.fastCapabilityFailure()!!.label
    s.selected.conflict -> "请先确认会话归属"
    s.uncertainSend -> "请先核对上一次提交结果"
    s.timeline.activeTurn != null -> "任务完成后可切换 Fast"
    s.busy || s.sendBusy -> "当前操作完成后可切换 Fast"
    else -> null
}

@Composable
internal fun FastLightning(s: PocketState, onFast: (Boolean) -> Unit) {
    val reason = fastUnavailableReason(s)
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by androidx.compose.animation.core.animateFloatAsState(if (pressed) .94f else 1f, pocketPressSpring(), label = "fast-press")
    val c = Pocket.colors
    val on = s.advanced.fastMode
    PTooltip(reason ?: if (on) "关闭 Fast" else "开启 Fast") {
        Box(Modifier.size(48.dp).testTag("composer-fast")
            .graphicsLayer { scaleX = scale; scaleY = scale; alpha = if (reason == null) 1f else .45f }
            .semantics { stateDescription = tr(reason ?: if (on) "已开启" else "已关闭"); toggleableState = if (on) ToggleableState.On else ToggleableState.Off }
            .clickable(interactionSource = interaction, indication = null, enabled = reason == null, role = Role.Switch) { onFast(!on) },
            contentAlignment = Alignment.Center) {
            androidx.compose.animation.Crossfade(on, animationSpec = androidx.compose.animation.core.tween(pocketMotionMillis(120)), label = "fast-glyph") { selected ->
                PIcon(if (selected) PocketIcons.LightningFilled else PocketIcons.Lightning, "Fast", Modifier.size(21.dp),
                    tint = if (selected) effortAccent() else c.inkMuted)
            }
        }
    }
}

/** A 40dp toggle line: smaller than a menu item, still a full-width touch target. */
@Composable
private fun ModeRow(label: String, icon: androidx.compose.ui.graphics.vector.ImageVector, on: Boolean, enabled: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val c = Pocket.colors
    val taps = rememberPTaps()
    Row(modifier.fillMaxWidth().heightIn(min = 48.dp).clip(RoundedCornerShape(14.dp))
        .pocketPressable(enabled, Role.Switch, pressedScale = .985f, onClick = taps.then(onClick))
        .padding(start = 10.dp, end = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        PTapIcon(icon, taps.count, Modifier.size(17.dp), tint = if (enabled) c.ink else c.inkMuted.copy(alpha = .6f))
        PText(label, Modifier.weight(1f), style = Pocket.type.body, color = if (enabled) c.ink else c.inkMuted.copy(alpha = .7f),
            maxLines = 1, overflow = TextOverflow.Ellipsis)
        Box(Modifier.graphicsLayer { scaleX = .82f; scaleY = .82f }) { PocketToggle(on, null, enabled = enabled) }
    }
}

private fun effortEnabled(s: PocketState) = s.paired && !s.busy && !s.sendBusy && !s.uncertainSend &&
    s.selected?.conflict == false && s.selected?.archived == false

@Composable
private fun ModelsPage(s: PocketState, onSelect: (NativeModel, String?) -> Unit, onRetry: () -> Unit, selected: NativeModel?, onFast: ((Boolean) -> Unit)?) {
    val c = Pocket.colors
    val locationKind = LocalExecutionLocation.current?.kind
    // A single model-first page: no second confirmation or effort-first drill-down.
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clip(RoundedCornerShape(14.dp))
        .padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        PText("选择模型", Modifier.weight(1f), style = Pocket.type.label, color = c.inkMuted)
        if (onFast != null) FastLightning(s, onFast)
    }
    val ready = s.models.isNotEmpty()
    var query by rememberSaveable(s.selected?.key?.encoded) { mutableStateOf("") }
    var retries by remember { mutableIntStateOf(0) }
    if (!ready) {
        val status = if (s.modelCatalogError != null) ModelCatalogState.Failed
            else if (s.connectionLoading) ModelCatalogState.Loading
            else if (!s.online && s.modelCatalogError == null) ModelCatalogState.Offline else s.modelCatalogState
        val message = when (status) {
            ModelCatalogState.Idle -> "尚未读取模型目录"
            ModelCatalogState.Loading -> "正在读取模型目录"
            ModelCatalogState.Empty, ModelCatalogState.Ready -> "当前运行时未返回可用模型"
            ModelCatalogState.Unsupported -> "当前运行时不支持模型目录"
            ModelCatalogState.Offline -> when (locationKind) {
                ExecutionTargetKind.ThisPhone -> "此手机的 Codex 未连接，连接后可重新读取模型"
                ExecutionTargetKind.LinuxSsh -> "SSH 主机离线，连接后可重新读取模型"
                ExecutionTargetKind.Computer, null -> "电脑离线，连接后可重新读取模型"
            }
            ModelCatalogState.RuntimeUnavailable -> when (locationKind) {
                ExecutionTargetKind.ThisPhone -> "已连接此手机的 Codex，此会话暂无实时运行时"
                ExecutionTargetKind.LinuxSsh -> "SSH 主机已连接，此会话暂无实时运行时"
                ExecutionTargetKind.Computer, null -> "电脑已连接，此会话暂无实时运行时"
            }
            ModelCatalogState.Failed -> "模型目录读取失败"
        }
        Box(Modifier.padding(horizontal = 12.dp, vertical = 10.dp)) {
            if (status == ModelCatalogState.Loading) PocketProgressStatus(message)
            else PText(message, style = Pocket.type.body, color = c.inkMuted)
        }
        s.modelCatalogError?.takeIf { status == ModelCatalogState.Failed && it.isNotBlank() }?.let {
            PText(it, Modifier.padding(horizontal = 12.dp), style = Pocket.type.bodySmall, color = c.danger)
        }
        if (status != ModelCatalogState.Loading && status != ModelCatalogState.Unsupported)
            PocketMenuItem("重新读取", PocketIcons.Refresh, { retries++; onRetry() }, enabled = s.online, glyph = { PocketRefreshGlyph(retries) })
        return
    }
    val listState = rememberLazyListState()
    LaunchedEffect(query) { listState.scrollToItem(0) }
    ModelCatalogChoices(s.models, selected?.model, query, { query = it }, listState,
        onSelect = { onSelect(it, it.selectionEffort(s.effort)) })
}

/** Shared by ordinary chat and the assistant's two roles. The owner retains search and scroll. */
@Composable
internal fun ModelCatalogChoices(models: List<NativeModel>, selected: String?, query: String, onQuery: (String) -> Unit,
    listState: androidx.compose.foundation.lazy.LazyListState, onSelect: (NativeModel) -> Unit,
    listModifier: Modifier = Modifier, leading: (@Composable () -> Unit)? = null) {
    val c = Pocket.colors
    Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 4.dp).heightIn(min = 48.dp).clip(PocketOval)
        .background(c.fillStrong.copy(alpha = .8f)).padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        PIcon(PocketIcons.Search, null, Modifier.size(16.dp), tint = c.inkMuted)
        BasicTextField(query, onQuery, Modifier.weight(1f).testTag("model-search").semantics { contentDescription = tr("搜索模型") },
            singleLine = true, textStyle = Pocket.type.body.copy(color = c.ink), cursorBrush = SolidColor(c.accent),
            decorationBox = { inner -> Box { if (query.isEmpty()) PText("搜索模型", style = Pocket.type.body, color = c.inkMuted); inner() } })
    }
    val matches = remember(models, query) { models.filter { it.matchesModelQuery(query) }.distinctBy { it.id to it.model } }
    if (matches.isEmpty() && query.isNotBlank()) PText("没有匹配的模型", Modifier.padding(12.dp), style = Pocket.type.body, color = c.inkMuted)
    LazyColumn(listModifier.fillMaxWidth().heightIn(max = 240.dp).selectableGroup().testTag("model-list"), state = listState) {
        if (leading != null) item("inherit") { leading() }
        items(matches, key = { "${it.id.length}:${it.id}${it.model}" }) { model ->
            ModelRow(model.name.ifBlank { model.model }, model, selected == model.model) { onSelect(model) }
        }
    }
}

/** Mode UI extension point. Populate only from an explicitly negotiated native catalog. */
@Composable
internal fun NativeModeSelector(s: PocketState, onMode: (String?) -> Unit) {
    val context = LocalContext.current
    if (s.modes.isNotEmpty() && s.supports("collaborationMode/list")) {
        PText(context.getString(R.string.mode), style = Pocket.type.title)
        Column(Modifier.selectableGroup()) {
            EffortRow(context.getString(R.string.native_default), s.mode == null, nativeComposerControlsEnabled(s, "collaborationMode/list"), Modifier) { onMode(null) }
            s.modes.forEach { mode -> EffortRow(context.modeLabel(mode.mode, mode.name), s.mode == mode.mode, nativeComposerControlsEnabled(s, "collaborationMode/list"), Modifier) { onMode(mode.mode) } }
        }
    }
}
