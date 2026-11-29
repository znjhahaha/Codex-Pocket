package dev.codexpocket.app.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import kotlin.math.abs

internal data class AssistantDeliveryItem(val key: String, val artifact: AssistantArtifact)

/** Native execution replies belong in their conversation, not again in the file browser.
 * `result:<operationId>` is the retained result identity emitted by service_product.rs.
 * Authored text artifacts and every immutable file version remain available. */
internal fun assistantDeliveryItems(snapshot: AssistantSnapshot, taskId: String?): List<AssistantDeliveryItem> {
    val task = snapshot.tasks.firstOrNull { it.id == taskId }
    val thread = task?.let { snapshot.workThread(it) }
    val taskIds = if (thread == null) setOfNotNull(taskId) else
        snapshot.tasks.filter { snapshot.workThread(it) == thread }.map { it.id }.toSet()
    return snapshot.artifacts.asSequence()
        .filter { taskId == null || it.taskId in taskIds || (thread != null && it.threadId == thread) }
        .filterNot { it.kind == "text" && it.operationId != null && it.id == "result:${it.operationId}" }
        .distinctBy { it.id to it.version }
        .map { AssistantDeliveryItem("${it.id}@${it.version}", it) }.toList()
}

@Composable
internal fun AssistantDeliveryPage(taskId: String?, state: AssistantUiState, canAct: Boolean, act: (() -> AssistantAction) -> Unit,
    navigate: (String) -> Unit, open: (String, String) -> Unit) {
    val snapshot = state.snapshot ?: return
    var query by rememberSaveable(taskId) { mutableStateOf("") }
    val all = remember(snapshot, taskId) { assistantDeliveryItems(snapshot, taskId) }
    val items = remember(all, query) { all.filter { query.isBlank() || it.artifact.name.contains(query, true) } }
    var selected by rememberSaveable(taskId) { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val saved = rememberSaveableStateHolder()
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    Column(Modifier.fillMaxSize().testTag("assistant-delivery-page").padding(vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (taskId == null) PTextField(query, { query = it }, Modifier.padding(horizontal = 16.dp).testTag("assistant-artifact-filter"),
            placeholder = "查找文件", singleLine = true, leading = { PIcon(PocketIcons.Search, null, Modifier.size(18.dp)) })
        if (items.isEmpty()) Box(Modifier.weight(1f).fillMaxWidth().padding(20.dp), contentAlignment = Alignment.Center) {
            AssistantPageNote(if (query.isNotBlank()) "没有匹配的文件" else "工作中交付的文件会保留在这里。")
        } else key(taskId, items.map { it.key }) {
            val pager = rememberPPager(items.size, items.indexOfFirst { it.key == selected }.coerceAtLeast(0))
            LaunchedEffect(pager.page) { selected = items[pager.page].key }
            if (items.size > 1) Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween) {
                PIconButton(PocketIcons.ChevronLeft, "上一个文件", { pager.open(pager.page - 1, scope) },
                    Modifier.testTag("assistant-delivery-previous"), enabled = pager.page > 0)
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    PText("${pager.page + 1} / ${items.size}", Modifier.testTag("assistant-delivery-position"), style = Pocket.type.labelSmall, color = c.inkMuted)
                    if (items.size <= 8) PPageDots(pager, dot = 4.dp, gap = 6.dp)
                }
                PIconButton(PocketIcons.ChevronRight, "下一个文件", { pager.open(pager.page + 1, scope) },
                    Modifier.testTag("assistant-delivery-next"), enabled = pager.page < items.lastIndex)
            }
            PPager(pager, Modifier.weight(1f).fillMaxWidth().testTag("assistant-delivery-pager")) { index, offset ->
                val item = items[index]
                saved.SaveableStateProvider(item.key) {
                    LazyColumn(Modifier.fillMaxSize().testTag("assistant-delivery-content:${item.key}").graphicsLayer {
                        translationX = if (motion) offset() * size.width * .04f else 0f
                        alpha = if (motion) 1f - .15f * abs(offset()).coerceIn(0f, 1f) else 1f
                    }, contentPadding = PaddingValues(horizontal = 20.dp, vertical = 12.dp)) {
                        item { AssistantArtifactDetails(item.artifact, state, canAct, act, navigate, open, embedded = true) }
                    }
                }
            }
        }
    }
}
