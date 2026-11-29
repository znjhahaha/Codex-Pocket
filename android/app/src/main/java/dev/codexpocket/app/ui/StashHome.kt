package dev.codexpocket.app.ui

import dev.codexpocket.app.ui.kit.*
import android.app.StatusBarManager
import android.content.ComponentName
import android.os.Build
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.StashTileService
import dev.codexpocket.app.data.*
import kotlinx.coroutines.launch

internal val LocalStash = staticCompositionLocalOf<StashService?> { null }
/** Encoded thread key -> numbers of the notes sent to it, for the `#N` tag on conversation rows. */
internal val LocalStashChatTags = staticCompositionLocalOf<Map<String, List<Int>>> { emptyMap() }

internal fun stashChatTags(notes: List<StashNote>): Map<String, List<Int>> = notes.flatMap { note -> note.links.map { it.chat to note.id } }
    .groupBy({ it.first }, { it.second }).mapValues { (_, ids) -> ids.distinct().sorted() }

@Composable
internal fun StashStatusBadge(status: StashStatus) = PBadge(status.label, tone = when (status) {
    StashStatus.Collect -> PTone.Neutral
    StashStatus.Ready -> PTone.Accent
    StashStatus.Doing -> PTone.Warning
    StashStatus.Done -> PTone.Positive
})

/** The home header on the 灵感 tab: what is open and what waits for the computer, and the button for a new note. */
@Composable
internal fun StashHeader(onNew: () -> Unit) {
    val stash = LocalStash.current
    val notes = stash?.store?.notes?.collectAsState()?.value.orEmpty()
    val ai = stash?.ai?.state?.collectAsState()?.value
    val open = notes.count { it.status != StashStatus.Done }
    val waiting = ai?.jobs?.size ?: 0
    val summary = listOfNotNull(if (notes.isEmpty()) "随手记，离线也能用" else "$open 条未完成", "$waiting 条等 AI".takeIf { waiting > 0 }).joinToString(" · ")
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        PocketGlassSurface(shape = PocketOval, modifier = Modifier.weight(1f).testTag("stash-header")) {
            Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = 16.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                PocketDestinationTitle("灵感", Modifier.semantics { heading() })
                PText(summary, Modifier.weight(1f), style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        val taps = rememberPTaps()
        PocketGlassSurface(onClick = taps.then(onNew), shape = CircleShape, modifier = Modifier.size(48.dp).testTag("stash-new")
            .semantics { contentDescription = "记一条灵感" }) {
            Box(Modifier.fillMaxSize().clip(CircleShape).background(androidx.compose.ui.graphics.Color(0xFF222222)), contentAlignment = Alignment.Center) {
                PTapIcon(PocketIcons.Edit, taps.count, Modifier.size(21.dp), tint = androidx.compose.ui.graphics.Color.White)
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class, androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
internal fun StashHome(stash: StashService, s: PocketState, onOpen: (Int) -> Unit, onNew: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val notes by stash.store.notes.collectAsState()
    val settings by stash.store.settings.collectAsState()
    val loaded by stash.store.loaded.collectAsState()
    val ai by stash.ai.state.collectAsState()
    var query by rememberSaveable { mutableStateOf("") }
    var statuses by remember { mutableStateOf(emptySet<StashStatus>()) }
    var within by rememberSaveable { mutableStateOf(StashWithin.All) }
    var projects by remember { mutableStateOf(emptySet<String>()) }
    var showDone by rememberSaveable { mutableStateOf(false) }
    var selection by remember { mutableStateOf(emptySet<Int>()) }
    var filterMenu by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    var confirmMerge by remember { mutableStateOf(false) }
    var chooseProject by remember { mutableStateOf(false) }
    val filterAnchor = rememberPAnchor()
    val filter = StashFilter(query, statuses, within, projects, showDone)
    val groups = remember(notes, filter) { filter.groups(notes) }
    val knownProjects = remember(notes, s.chats) { (notes.mapNotNull { it.project } + s.chats.map { it.cwd }).filter(String::isNotBlank).distinct().sorted() }
    val chats = remember(s.chats) { s.chats.associateBy { it.key.encoded } }
    val insets = LocalHomeContentPadding.current
    LaunchedEffect(notes) { selection = selection.filterTo(mutableSetOf()) { id -> notes.any { it.id == id } } }

    Column(Modifier.fillMaxSize().padding(top = insets.calculateTopPadding()).testTag("stash-home")) {
        if (selection.isEmpty()) Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            PTextField(query, { query = it }, Modifier.weight(1f).testTag("stash-search"), placeholder = "搜索灵感", singleLine = true,
                leading = { PIcon(PocketIcons.Search, null, Modifier.size(18.dp)) },
                trailing = if (query.isNotEmpty()) ({ PIconButton(PocketIcons.Close, "清除搜索", { query = "" }) }) else null)
            Box(Modifier.pocketAnchor(filterAnchor)) {
                PIconButton(PocketIcons.Tune, if (filter.active) "筛选（已启用）" else "筛选", { filterMenu = true },
                    tint = if (filter.active || showDone) Pocket.colors.accent else androidx.compose.ui.graphics.Color.Unspecified)
            }
        } else Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            PIconButton(PocketIcons.Close, "取消选择", { selection = emptySet() })
            PText("已选 ${selection.size} 条", Modifier.weight(1f), style = Pocket.type.titleSmall)
            val allPinned = selection.all { id -> notes.firstOrNull { it.id == id }?.pinned == true }
            PIconButton(PocketIcons.PushPin, if (allPinned) "取消置顶" else "置顶", {
                val ids = selection; scope.launch { ids.forEach { id -> stash.store.update(id) { it.copy(pinned = !allPinned) } } }
            })
            PIconButton(PocketIcons.Folder, "关联项目", { chooseProject = true })
            PIconButton(PocketIcons.CallSplit, "合并", { confirmMerge = true }, enabled = selection.size >= 2)
            PIconButton(PocketIcons.DeleteOutline, "删除", { confirmDelete = true }, tint = Pocket.colors.danger)
        }
        ai.messages.lastOrNull()?.let { message ->
            Notice("#${message.note} ${message.text}", action = "知道了") { stash.ai.dismiss(message.serial) }
        }
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(start = 10.dp, end = 10.dp, top = 4.dp, bottom = insets.calculateBottomPadding())) {
            if (!settings.welcomed) item(key = "welcome") { StashWelcome(onTile = if (Build.VERSION.SDK_INT >= 33) ({
                context.getSystemService(StatusBarManager::class.java)?.requestAddTileService(ComponentName(context, StashTileService::class.java),
                    "记一条", android.graphics.drawable.Icon.createWithResource(context, dev.codexpocket.app.R.drawable.ic_stash_tile), context.mainExecutor) { }
            }) else null, onDismiss = { scope.launch { stash.store.setSettings { it.copy(welcomed = true) } } }) }
            if (loaded && groups.empty) item(key = "empty") {
                Column(Modifier.fillMaxWidth().padding(vertical = 48.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    PIcon(PocketIcons.Lightbulb, null, Modifier.size(28.dp), tint = Pocket.colors.inkMuted)
                    PText(if (notes.isEmpty()) "还没有记下灵感" else "没有符合条件的灵感", style = Pocket.type.body, color = Pocket.colors.inkMuted)
                    if (notes.isEmpty()) PTextAction("记一条", onNew, leading = PocketIcons.Add)
                }
            }
            fun section(title: String?, list: List<StashNote>, faded: Boolean = false) {
                if (list.isEmpty()) return
                if (title != null) item(key = "heading:$title") {
                    PText(title, Modifier.padding(start = 12.dp, top = 14.dp, bottom = 4.dp), style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted)
                }
                items(list, key = { "note:${it.id}" }) { note ->
                    StashRow(note, s, chats, selected = note.id in selection, selecting = selection.isNotEmpty(), faded = faded,
                        pending = ai.pending(note.id).isNotEmpty(),
                        onClick = { if (selection.isNotEmpty()) selection = selection.toggled(note.id) else onOpen(note.id) },
                        onLongClick = { selection = selection.toggled(note.id) })
                }
            }
            section(if (groups.pinned.isNotEmpty()) "置顶" else null, groups.pinned)
            section(if (groups.pinned.isNotEmpty() && groups.others.isNotEmpty()) "其他" else null, groups.others)
            section("已完成", groups.done, faded = true)
        }
    }
    if (filterMenu) PMenu("筛选", { filterMenu = false }, filterAnchor, widthDp = 260f) {
        PText("状态", Modifier.padding(horizontal = 12.dp, vertical = 6.dp), style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted)
        StashStatus.entries.forEach { status ->
            PRow(status.label, { statuses = statuses.toggled(status) }, trailing = { PCheck(status in statuses, null) })
        }
        PRow("显示已完成", { showDone = !showDone }, trailing = { PCheck(showDone, null) })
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
    if (confirmDelete) PDialog("删除 ${selection.size} 条灵感", { confirmDelete = false }, "删除", {
        val ids = selection; confirmDelete = false; selection = emptySet(); scope.launch { stash.store.delete(ids) }
    }, text = "这些灵感和它们的图片、附件会从手机上删除，不能恢复。", destructive = true)
    if (confirmMerge) PDialog("合并 ${selection.size} 条灵感", { confirmMerge = false }, "合并", {
        val ids = selection; confirmMerge = false; selection = emptySet(); scope.launch { stash.store.merge(ids)?.let { onOpen(it.id) } }
    }, text = "内容按编号顺序并入 #${selection.minOrNull() ?: ""}，图片和关联的会话一起带过去，其余几条随后删除。")
    if (chooseProject) StashProjectPicker(knownProjects, current = null, onDismiss = { chooseProject = false }) { project ->
        val ids = selection; chooseProject = false
        scope.launch { ids.forEach { id -> stash.store.update(id) { it.copy(project = project) } } }
    }
}

private fun <T> Set<T>.toggled(value: T) = if (value in this) this - value else this + value

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun StashRow(note: StashNote, s: PocketState, chats: Map<String, ChatEntity>, selected: Boolean, selecting: Boolean, faded: Boolean,
    pending: Boolean, onClick: () -> Unit, onLongClick: () -> Unit) {
    val context = LocalContext.current
    val c = Pocket.colors
    val preview = remember(note.body, note.title) { StashText.preview(note.body, skipFirst = note.title.isBlank()) }
    val live = note.links.lastOrNull()?.let { link -> chats[link.chat]?.let { chat -> link to homeChatStatus(s, chat) } }
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(if (selected) c.accentSoft.copy(alpha = .45f) else androidx.compose.ui.graphics.Color.Transparent)
        .combinedClickable(onClick = onClick, onLongClick = onLongClick, onLongClickLabel = "选择", role = Role.Button)
        .semantics { stateDescription = listOfNotNull(note.status.label, "已选中".takeIf { selected }).joinToString("，") }
        .graphicsLayer { alpha = if (faded) .55f else 1f }
        .testTag("stash-row-${note.id}").padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        if (selecting) PCheck(selected, null)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                PText("#${note.id}", style = Pocket.type.labelSmall, color = c.inkMuted)
                if (note.pinned) PIcon(PocketIcons.PushPin, "已置顶", Modifier.size(13.dp), tint = c.inkMuted)
                PText(note.displayTitle, Modifier.weight(1f), style = Pocket.type.body, maxLines = 1, overflow = TextOverflow.Ellipsis)
                StashStatusBadge(note.status)
            }
            val detail = listOfNotNull(preview.takeIf(String::isNotBlank), note.project?.let(::projectName)?.let { "@$it" }).joinToString(" · ")
            if (detail.isNotBlank()) PText(detail, style = Pocket.type.bodySmall, color = c.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (live != null || pending) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                if (pending) { PSpinner(Modifier.size(11.dp), 1.5.dp); PText("AI 等待电脑处理", style = Pocket.type.caption, color = c.inkMuted) }
                if (live != null) {
                    val (link, status) = live
                    Box(Modifier.size(6.dp).background(if (status == "inProgress") c.accent else c.inkFaint, CircleShape))
                    PText("${context.stateLabel(status)} · ${chats[link.chat]?.title?.ifBlank { null } ?: link.title}", style = Pocket.type.caption,
                        color = c.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
}

@Composable
private fun StashWelcome(onTile: (() -> Unit)?, onDismiss: () -> Unit) {
    PCard(Modifier.fillMaxWidth().padding(horizontal = 6.dp, vertical = 6.dp).testTag("stash-welcome")) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            PText("灵感：随手记的收件箱", style = Pocket.type.titleSmall)
            PText("想到什么先记下来，不用想放哪里。之后可以让电脑上的 Codex 帮你说清楚，再一键交给某个项目去实施。" +
                "发出去的消息带着 [Stash #编号]，这里会自己记下是哪个会话在做。", style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted)
            PText("最快的入口是快捷设置里的「记一条」磁贴，也可以长按 Pocket 图标，或在别的 App 里分享到「存到灵感」。",
                style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (onTile != null) PButton("添加磁贴", onTile, kind = PButtonKind.Secondary)
                PButton("知道了", onDismiss, kind = PButtonKind.Secondary)
            }
        }
    }
}

@Composable
internal fun StashProjectPicker(projects: List<String>, current: String?, onDismiss: () -> Unit, onChoose: (String?) -> Unit) {
    var typed by remember { mutableStateOf("") }
    PSheet("关联项目", onDismiss, subtitle = "记下这个项目，实施时默认用它", maxHeightFraction = .7f) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            projects.forEach { project -> PRow(projectName(project), { onChoose(project) }, subtitle = project, icon = PocketIcons.Folder, selected = project == current) }
            PTextField(typed, { typed = it }, placeholder = "或输入项目目录", singleLine = true,
                trailing = if (typed.isNotBlank()) ({ PIconButton(PocketIcons.Check, "使用这个目录", { onChoose(typed.trim()) }) }) else null)
            if (current != null) PRow("取消关联", { onChoose(null) }, icon = PocketIcons.Close)
        }
    }
}
