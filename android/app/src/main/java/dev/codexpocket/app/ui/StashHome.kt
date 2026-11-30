package dev.codexpocket.app.ui

import dev.codexpocket.app.ui.kit.*
import android.app.StatusBarManager
import android.content.ComponentName
import android.os.Build
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyItemScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.StashTileService
import dev.codexpocket.app.StashInboxWidgetProvider
import dev.codexpocket.app.data.*
import kotlinx.coroutines.launch

private fun <T> Set<T>.toggled(value: T) = if (value in this) this - value else this + value

/**
 * The notes as an inbox: what was written, newest first under the day it was written, and at the foot of the page the
 * line the next one is written into. Search, filters and choosing several stay out of the way until asked for.
 */
@Composable
internal fun StashHome(stash: StashService, s: PocketState, onOpen: (Int) -> Unit, onNew: () -> Unit, nowMs: Long = System.currentTimeMillis()) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val motion = rememberPocketMotion()
    val notes by stash.store.notes.collectAsState()
    val settings by stash.store.settings.collectAsState()
    val loaded by stash.store.loaded.collectAsState()
    val ai by stash.ai.state.collectAsState()
    val search = LocalHomeSearchCoordinator.current
    val searching = search?.stashExpanded == true
    var query by rememberSaveable { mutableStateOf("") }
    var quick by rememberSaveable { mutableStateOf("") }
    var statuses by remember { mutableStateOf(emptySet<StashStatus>()) }
    var within by rememberSaveable { mutableStateOf(StashWithin.All) }
    var projects by remember { mutableStateOf(emptySet<String>()) }
    var showDone by rememberSaveable { mutableStateOf(false) }
    var selection by remember { mutableStateOf(emptySet<Int>()) }
    var filterMenu by remember { mutableStateOf(false) }
    val todoOnly = search?.stashTodoOnly == true
    var quickTodo by rememberSaveable { mutableStateOf(false) }
    // Deleted notes leave the list at once and the phone a few seconds later, unless they are asked back.
    var removed by remember { mutableStateOf(emptySet<Int>()) }
    var confirmMerge by remember { mutableStateOf(false) }
    var chooseProject by remember { mutableStateOf(false) }
    val filterAnchor = rememberPAnchor()
    val list = rememberLazyListState()
    val filter = StashFilter(if (searching) query else "", statuses, within, projects, showDone, todoOnly)
    val kept = remember(notes, removed) { if (removed.isEmpty()) notes else notes.filterNot { it.id in removed } }
    val groups = remember(kept, filter) { filter.groups(kept) }
    val finished = remember(kept, filter) { filter.copy(showDone = true).groups(kept).done.size }
    // Under each day the notes keep the order they were written in; the days themselves run from today back.
    val days = remember(groups.others, nowMs / 60_000) {
        groups.others.groupBy { stashDay(it.created, nowMs) }.toList().sortedBy { (day, _) -> StashDays.indexOf(day) }
    }
    val knownProjects = remember(notes, s.chats) { (notes.mapNotNull { it.project } + s.chats.map { it.cwd }).filter(String::isNotBlank).distinct().sorted() }
    val chats = remember(s.chats) { s.chats.associateBy { it.key.encoded } }
    val allTags = remember(notes) { notes.flatMap { StashText.tags(it.title + "\n" + it.body) }.groupingBy { it }.eachCount().entries
        .sortedWith(compareByDescending<Map.Entry<String, Int>> { it.value }.thenBy { it.key }).map { it.key } }
    val tags = allTags.take(12)
    val hasTasks = remember(notes) { stashOpenTasks(notes) > 0 }
    // A tag being written on the quick line is finished from the ones already in use.
    val tagStart = stashTagBeingWritten(quick)
    val tagOptions = if (tagStart == null) emptyList() else allTags.filter { it.startsWith(tagStart, ignoreCase = true) && !it.equals(tagStart, ignoreCase = true) }.take(8)
    val insets = LocalHomeContentPadding.current
    val searchFocus = remember { FocusRequester() }
    LaunchedEffect(notes) { selection = selection.filterTo(mutableSetOf()) { id -> notes.any { it.id == id } } }
    LaunchedEffect(searching) { if (searching) runCatching { searchFocus.requestFocus() } else query = "" }
    // Among the to-dos, what is written is one; going in or out of that view sets the mark, coming back to the page does not.
    val todoViewSeen = remember { mutableStateOf(todoOnly) }
    LaunchedEffect(todoOnly) { if (todoViewSeen.value != todoOnly) { todoViewSeen.value = todoOnly; quickTodo = todoOnly } }
    LaunchedEffect(removed) {
        val ids = removed
        if (ids.isEmpty()) return@LaunchedEffect
        pocketPause(StashUndoMillis)
        stash.store.delete(ids)
        removed = removed - ids
    }
    val leaving by rememberUpdatedState(removed)
    DisposableEffect(stash) { onDispose { if (leaving.isNotEmpty()) stash.deleteDetached(leaving) } }

    /** Keeps what is on the line as a note of its own. Nothing is asked: the note can be given a title, a project or a status later. */
    fun keep(open: Boolean) {
        val words = StashText.quick(quick.trim(), quickTodo)
        if (words.isBlank()) { if (open) onNew(); return }
        quick = ""
        scope.launch {
            val saved = stash.store.save(stash.store.draft().copy(body = words)) ?: return@launch
            if (open) onOpen(saved.id) else list.requestScrollToItem(0)
        }
    }

    Column(Modifier.fillMaxSize().padding(top = insets.calculateTopPadding()).testTag("stash-home")) {
        if (selection.isNotEmpty()) Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            PIconButton(PocketIcons.Close, "取消选择", { selection = emptySet() })
            PText("已选 ${selection.size} 条", Modifier.weight(1f), style = Pocket.type.titleSmall)
            val allPinned = selection.all { id -> notes.firstOrNull { it.id == id }?.pinned == true }
            PIconButton(PocketIcons.PushPin, if (allPinned) "取消置顶" else "置顶", {
                val ids = selection; scope.launch { ids.forEach { id -> stash.store.update(id) { it.copy(pinned = !allPinned) } } }
            })
            PIconButton(PocketIcons.Folder, "关联项目", { chooseProject = true })
            PIconButton(PocketIcons.CallSplit, "合并", { confirmMerge = true }, enabled = selection.size >= 2)
            PIconButton(PocketIcons.DeleteOutline, "删除", { removed = removed + selection; selection = emptySet() }, Modifier.testTag("stash-delete"), tint = Pocket.colors.danger)
        } else if (searching) Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            PTextField(query, { query = it }, Modifier.weight(1f).focusRequester(searchFocus).testTag("stash-search"), placeholder = "搜索灵感", singleLine = true,
                leading = { PIcon(PocketIcons.Search, null, Modifier.size(18.dp)) },
                trailing = if (query.isNotEmpty()) ({ PIconButton(PocketIcons.Close, "清除搜索", { query = "" }) }) else null)
            Box(Modifier.pocketAnchor(filterAnchor)) {
                PIconButton(PocketIcons.Tune, if (filter.active) "筛选（已启用）" else "筛选", { filterMenu = true },
                    tint = if (filter.active) Pocket.colors.accent else androidx.compose.ui.graphics.Color.Unspecified)
            }
        }
        // Tags are just `#词` in the words; while searching, the ones in use are one tap away.
        if (searching && selection.isEmpty() && (tags.isNotEmpty() || hasTasks || todoOnly)) Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 2.dp).testTag("stash-tags"), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            if (hasTasks || todoOnly) PPill("待办", todoOnly, { search?.stashTodoOnly = !todoOnly }, Modifier.testTag("stash-todo-pill"), leading = PocketIcons.Checklist)
            tags.forEach { tag ->
                val chosen = query.trim() == "#$tag"
                PPill("#$tag", chosen, { query = if (chosen) "" else "#$tag" }, Modifier.testTag("stash-tag:$tag"))
            }
        }
        ai.messages.lastOrNull()?.let { message ->
            Notice("#${message.note} ${message.text}", action = "知道了") { stash.ai.dismiss(message.serial) }
        }
        LazyColumn(Modifier.weight(1f).fillMaxWidth().testTag("stash-list"), state = list,
            contentPadding = PaddingValues(start = 10.dp, end = 10.dp, top = 4.dp, bottom = 12.dp)) {
            fun LazyItemScope.moving(): Modifier = if (motion) Modifier.animateItem(PocketMotion.enter(), PocketMotion.state(), PocketMotion.exit()) else Modifier
            if (!settings.welcomed) item(key = "welcome") { StashWelcome(
                onWidget = if (StashInboxWidgetProvider.canPin(context)) ({ StashInboxWidgetProvider.pin(context) }) else null,
                onTile = if (Build.VERSION.SDK_INT >= 33) ({
                    context.getSystemService(StatusBarManager::class.java)?.requestAddTileService(ComponentName(context, StashTileService::class.java),
                        "记一条", android.graphics.drawable.Icon.createWithResource(context, dev.codexpocket.app.R.drawable.ic_stash_tile), context.mainExecutor) { }
                }) else null, onDismiss = { scope.launch { stash.store.setSettings { it.copy(welcomed = true) } } }) }
            if (filter.active && !searching) item(key = "filtered") {
                Row(Modifier.fillMaxWidth().padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    PText("只显示符合筛选的灵感", Modifier.weight(1f).padding(start = 8.dp), style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted)
                    PTextAction("清除筛选", { statuses = emptySet(); within = StashWithin.All; projects = emptySet() }, Modifier.testTag("stash-filter-clear"))
                }
            }
            if (loaded && groups.empty && (finished == 0 || filter.query.isNotBlank() || filter.active || todoOnly)) item(key = "empty") {
                Column(Modifier.fillMaxWidth().padding(vertical = 48.dp).testTag("stash-empty"), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    PIcon(PocketIcons.Lightbulb, null, Modifier.size(28.dp), tint = Pocket.colors.inkMuted)
                    PText(if (kept.isEmpty()) "还没有灵感，在下面写一句试试" else if (todoOnly && filter.query.isBlank() && !filter.active) "待办都做完了" else "没有符合条件的灵感",
                        style = Pocket.type.body, color = Pocket.colors.inkMuted)
                }
            }
            fun section(title: String, shown: List<StashNote>) {
                if (shown.isEmpty()) return
                item(key = "heading:$title") {
                    PText(title, Modifier.padding(start = 20.dp, top = 12.dp, bottom = 2.dp).semantics { heading() }, style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted)
                }
                items(shown, key = { "note:${it.id}" }) { note ->
                    StashCard(note, s, chats, nowMs, selected = note.id in selection, selecting = selection.isNotEmpty(), pending = ai.pending(note.id).isNotEmpty(),
                        // A note that has just been kept fades in at the head of its day while the others make room.
                        modifier = moving(),
                        onClick = { if (selection.isNotEmpty()) selection = selection.toggled(note.id) else onOpen(note.id) },
                        onLongClick = { selection = selection.toggled(note.id) },
                        onDone = { done -> scope.launch { stash.store.update(note.id) { it.copy(status = if (done) StashStatus.Done else StashStatus.Collect) } } },
                        onTask = { line -> scope.launch { stash.store.update(note.id) { it.withTaskToggled(line) } } }, openOnly = todoOnly)
                }
            }
            section("置顶", groups.pinned)
            days.forEach { (day, shown) -> section(day, shown) }
            // Finished notes are kept, folded away under one line.
            if (finished > 0 && StashStatus.Done !in statuses) item(key = "finished") {
                PRow(if (showDone) "收起已完成" else "已完成 · $finished", { showDone = !showDone }, Modifier.padding(horizontal = 6.dp, vertical = 6.dp).testTag("stash-finished").then(moving()),
                    icon = PocketIcons.CheckCircle, trailing = { PToggleGlyph(MotionGlyphs.Chevron, showDone, Modifier.size(16.dp), tint = Pocket.colors.inkMuted) })
            }
            section(if (StashStatus.Done in statuses) "已完成" else "已完成的灵感", groups.done)
        }
        if (removed.isNotEmpty()) StashUndoBar(removed.size, { removed = emptySet() }, Modifier.padding(horizontal = 12.dp, vertical = 2.dp))
        if (selection.isEmpty() && tagOptions.isNotEmpty()) Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 2.dp).testTag("stash-quick-tags"), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            tagOptions.forEach { tag ->
                PPill("#$tag", false, { quick = quick.dropLast(tagStart.orEmpty().length) + tag + " " }, Modifier.testTag("stash-quick-tag:$tag"))
            }
        }
        if (selection.isEmpty()) StashQuickBar(quick, { quick = it }, { keep(open = false) }, { keep(open = true) },
            Modifier.padding(start = 12.dp, end = 12.dp, top = 6.dp, bottom = (insets.calculateBottomPadding() - 8.dp).coerceAtLeast(8.dp)),
            todo = quickTodo, onTodo = { quickTodo = it })
        else Spacer(Modifier.height(insets.calculateBottomPadding()))
    }
    if (filterMenu) PMenu("筛选", { filterMenu = false }, filterAnchor, widthDp = 260f) {
        PText("状态", Modifier.padding(horizontal = 12.dp, vertical = 6.dp), style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted)
        StashStatus.entries.forEach { status ->
            PRow(status.label, { statuses = statuses.toggled(status) }, trailing = { PCheck(status in statuses, null) })
        }
        PDivider(Modifier.padding(vertical = 4.dp))
        PText("时间", Modifier.padding(horizontal = 12.dp, vertical = 6.dp), style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted)
        StashWithin.entries.forEach { option -> PRow(option.label, { within = option }, selected = within == option) }
        if (knownProjects.isNotEmpty()) {
            PDivider(Modifier.padding(vertical = 4.dp))
            PText("项目", Modifier.padding(horizontal = 12.dp, vertical = 6.dp), style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted)
            knownProjects.forEach { project ->
                PRow(projectName(project), { projects = projects.toggled(project) }, subtitle = project, trailing = { PCheck(project in projects, null) })
            }
        }
        if (filter.active) PRow("清除筛选", { statuses = emptySet(); within = StashWithin.All; projects = emptySet() }, icon = PocketIcons.Close)
    }
    if (confirmMerge) PDialog("合并 ${selection.size} 条灵感", { confirmMerge = false }, "合并", {
        val ids = selection; confirmMerge = false; selection = emptySet(); scope.launch { stash.store.merge(ids)?.let { onOpen(it.id) } }
    }, text = "内容按编号顺序并入 #${selection.minOrNull() ?: ""}，图片和关联的会话一起带过去，其余几条随后删除。")
    if (chooseProject) StashProjectPicker(knownProjects, current = null, onDismiss = { chooseProject = false }) { project ->
        val ids = selection; chooseProject = false
        scope.launch { ids.forEach { id -> stash.store.update(id) { it.copy(project = project) } } }
    }
}
