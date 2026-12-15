package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import kotlinx.coroutines.launch
import kotlinx.serialization.json.*

/** One dock entry, with the ordinary chat catalog and effort slider inside Pocket's standard popover. */
@Composable
internal fun AssistantModelControls(state: AssistantUiState, models: List<NativeModel>, connected: Boolean, visible: Boolean,
    act: (() -> AssistantAction) -> Unit) {
    val snapshot = state.snapshot
    val scopeId = snapshot?.scopeId ?: snapshot?.runtimeId.orEmpty()
    var opened by rememberSaveable(state.computerId, scopeId) { mutableStateOf(false) }
    var role by rememberSaveable(state.computerId, scopeId) { mutableIntStateOf(0) }
    var chiefQuery by rememberSaveable(state.computerId, scopeId) { mutableStateOf("") }
    var workQuery by rememberSaveable(state.computerId, scopeId) { mutableStateOf("") }
    var browseChief by rememberSaveable(state.computerId, scopeId) { mutableStateOf(false) }
    var browseWork by rememberSaveable(state.computerId, scopeId) { mutableStateOf(false) }
    val chiefList = rememberLazyListState()
    val workList = rememberLazyListState()
    val scope = rememberCoroutineScope()
    val anchor = rememberPAnchor()
    val context = LocalContext.current
    LaunchedEffect(opened, visible, connected, state.computerId, scopeId) {
        if (visible && opened && connected) act { AssistantAction("assistant/read", buildJsonObject { put("models", true) }) }
    }
    val enabled = connected && scopeId.isNotBlank() && !state.busy("assistant/settings/update") &&
        snapshot?.errorCode != "assistant_unavailable_on_device"
    if (!visible) return
    val settings = snapshot?.settings
    val assistantModel = modelMenuSelection(models, settings?.coordinatorModel ?: settings?.model, NativeModel::model, NativeModel::isDefault)
    val modelLabel = assistantModel?.name?.ifBlank { assistantModel.model } ?: settings?.coordinatorModel ?: settings?.model
        ?: if (settings == null) "模型加载中" else "继承默认模型"
    val assistantEffort = settings?.coordinatorEffort ?: settings?.effort ?: assistantModel?.defaultEffort?.takeIf { assistantModel.supportsEffort(it) }
    val effortLabel = assistantEffort?.let(context::effortLabel) ?: if (settings == null) "强度加载中" else "继承强度"
    val entryInteraction = remember { MutableInteractionSource() }
    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.CenterStart) {
        Box(Modifier.testTag("assistant-model-open")
            .semantics { contentDescription = tr("助理模型：$modelLabel，思考强度：$effortLabel"); if (!enabled) disabled() }
            .pocketPressable(enabled, Role.Button, entryInteraction, pressedScale = 1f, highlight = false) { opened = true }.pocketMinTouch()) {
        PocketGlassSurface(Modifier.pocketAnchor(anchor), PocketRadii.capsule, interactionSource = entryInteraction) {
            Row(Modifier.heightIn(min = 44.dp).padding(horizontal = 14.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                PIcon(PocketIcons.Settings, null, Modifier.size(16.dp), tint = Pocket.colors.inkMuted)
                PText(modelLabel, Modifier.weight(1f, fill = false).testTag("assistant-model-label"), style = Pocket.type.labelSmall,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                PText("· $effortLabel", style = Pocket.type.labelSmall,
                    color = if (assistantEffort == PersistentEffort) Pocket.colors.persistentInk else Pocket.colors.inkMuted)
                PIcon(PocketIcons.ExpandMore, null, Modifier.size(14.dp), tint = Pocket.colors.inkMuted)
            }
        }
        }
    }
    if (!opened) return
    val coordinator = role == 0
    val selected = if (coordinator) settings?.coordinatorModel else settings?.model
    val effective = selected ?: if (coordinator) settings?.model else null
    val model = modelMenuSelection(models, effective, NativeModel::model, NativeModel::isDefault)
    val explicitEffort = if (coordinator) settings?.coordinatorEffort else settings?.effort
    val effectiveEffort = explicitEffort ?: if (coordinator) settings?.effort else null
    val query = if (coordinator) chiefQuery else workQuery
    val list = if (coordinator) chiefList else workList
    val browsing = (if (coordinator) browseChief else browseWork) || model == null
    fun browse(value: Boolean) { if (coordinator) browseChief = value else browseWork = value }
    val catalog = remember(models, selected) {
        if (selected == null || models.any { it.model == selected }) models
        else listOf(NativeModel(selected, selected, "$selected（已保存）", "", emptyList(), "", false, false)) + models
    }
    PocketModal("选择模型", { opened = false }, sheet = false, anchor = anchor.bounds, anchored = true, menuWidth = 320f, below = false) {
        Column(Modifier.weight(1f, fill = false).padding(6.dp).fillMaxWidth().testTag("assistant-model-panel")) {
            Row(Modifier.fillMaxWidth().heightIn(min = 44.dp).testTag("assistant-model-handle"), verticalAlignment = Alignment.CenterVertically) {
                PSegmented(listOf("助理", "工作"), role, { role = it }, Modifier.weight(1f).testTag("assistant-model-role"), itemHeight = 32.dp)
                PIconButton(PocketIcons.Refresh, "重新读取目录", {
                    act { AssistantAction("assistant/read", buildJsonObject { put("models", true) }) }
                }, Modifier.testTag("assistant-model-retry"), enabled = connected && !state.busy("assistant/read"))
            }
            if (!browsing && model != null) {
                PRow(model.name.ifBlank { model.model }, { browse(true) }, Modifier.testTag("assistant-model-choose"))
            } else {
                ModelCatalogChoices(catalog, selected, query, { value ->
                    if (coordinator) chiefQuery = value else workQuery = value
                    scope.launch { list.scrollToItem(0) }
                }, list, onSelect = { chosen ->
                    if (enabled && models.any { it.id == chosen.id && it.model == chosen.model }) { act {
                        val selection = AssistantActions.model(scopeId, coordinator, chosen.model)
                        if (explicitEffort == null || chosen.supportsEffort(explicitEffort)) selection
                        else selection.copy(params = JsonObject(selection.params + ("patch" to JsonObject(selection.params.obj("patch") +
                            ((if (coordinator) "coordinator_effort" else "effort") to JsonNull)))))
                    }; browse(false) }
                }, listModifier = Modifier.weight(1f, fill = false), leading = {
                    PRow(if (coordinator) "跟随工作设置" else "跟随运行入口默认", {
                        if (enabled) { act { AssistantActions.model(scopeId, coordinator, null) }; browse(false) }
                    }, Modifier.testTag("assistant-model-inherit"), selected = selected == null)
                })
            }
            state.modelError?.let { PText(it, Modifier.padding(horizontal = 12.dp), style = Pocket.type.bodySmall, color = Pocket.colors.warning) }
            if (state.loading && models.isEmpty()) PocketProgressStatus("正在读取模型目录")
            // The ordinary chat slider stays outside the scrolling catalog.
            val choices = model?.effortChoices().orEmpty()
            val shown = effectiveEffort ?: model?.defaultEffort?.takeIf { it in choices }
            if (choices.isNotEmpty()) {
                PDivider(Modifier.padding(top = 4.dp))
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    PText("思考强度 · ${shown?.let(context::effortLabel) ?: "继承"}", Modifier.weight(1f).padding(start = 12.dp), style = Pocket.type.labelSmall,
                        color = if (shown == PersistentEffort && shown in choices) Pocket.colors.persistentInk else Pocket.colors.inkMuted)
                    PTextAction(if (coordinator) "跟随工作" else "默认", { act { AssistantActions.effort(scopeId, coordinator, null) } },
                        Modifier.testTag("assistant-effort-inherit"), enabled = enabled)
                }
                EffortTrack(choices, shown, shown in choices, enabled, shown?.let(context::effortLabel) ?: "继承") { value ->
                    act { AssistantActions.effort(scopeId, coordinator, value) }
                }
            }
        }
    }
}
