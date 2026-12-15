package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.toggleableState
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import java.time.Instant
import java.time.ZoneId
import java.time.temporal.ChronoUnit

internal val LocalStash = staticCompositionLocalOf<StashService?> { null }
/** Opens a note by number from wherever it is named (a token in a message or a draft). */
internal val LocalStashOpen = staticCompositionLocalOf<((Int) -> Unit)?> { null }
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

/** When a note was written, the way it would be said aloud. */
internal fun stashWhen(at: Long, now: Long, zone: ZoneId = ZoneId.systemDefault()): String {
    if (at <= 0) return ""
    val minutes = (now - at) / 60_000
    val time = Instant.ofEpochMilli(at).atZone(zone)
    val today = Instant.ofEpochMilli(now).atZone(zone).toLocalDate()
    val day = time.toLocalDate()
    return when {
        minutes < 1 -> "刚刚"
        minutes < 60 -> "$minutes 分钟前"
        day == today -> "%d:%02d".format(time.hour, time.minute)
        day == today.minusDays(1) -> "昨天"
        day.year == today.year -> "${day.monthValue}月${day.dayOfMonth}日"
        else -> "${day.year}年${day.monthValue}月${day.dayOfMonth}日"
    }
}

/** The headings of the list, nearest first. */
internal val StashDays = listOf("今天", "昨天", "近 7 天", "更早")

/** The heading a note is filed under: recent days by name, the rest together. */
internal fun stashDay(at: Long, now: Long, zone: ZoneId = ZoneId.systemDefault()): String {
    val days = ChronoUnit.DAYS.between(Instant.ofEpochMilli(at).atZone(zone).toLocalDate(), Instant.ofEpochMilli(now).atZone(zone).toLocalDate())
    return when { days <= 0 -> "今天"; days == 1L -> "昨天"; days < 7 -> "近 7 天"; else -> "更早" }
}

/** The home header on the 灵感 tab: how much is open, and the way into search. Writing starts at the bottom of the page. */
@Composable
internal fun StashHeader() {
    val stash = LocalStash.current
    val search = LocalHomeSearchCoordinator.current
    val notes = stash?.store?.notes?.collectAsState()?.value.orEmpty()
    val ai = stash?.ai?.state?.collectAsState()?.value
    val open = notes.count { it.status != StashStatus.Done }
    val waiting = ai?.jobs?.size ?: 0
    val todo = remember(notes) { stashOpenTasks(notes) }
    val todoOnly = search?.stashTodoOnly == true
    val summary = listOfNotNull(when {
        notes.isEmpty() -> "想到就记，离线也能用"
        todoOnly -> if (todo > 0) "只看待办 · $todo 项" else "待办都做完了"
        todo > 0 -> "$open 条未完成 · $todo 项待办"
        else -> "$open 条未完成"
    }, "$waiting 条等 AI".takeIf { waiting > 0 }).joinToString(" · ")
    val taps = rememberPTaps()
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        PocketGlassSurface(shape = PocketOval, modifier = Modifier.weight(1f).testTag("stash-header")) {
            Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = 16.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                PocketDestinationTitle("灵感", Modifier.semantics { heading() })
                PSwapText(summary, Modifier.weight(1f), style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted)
            }
        }
        // What is still to be done, across every note: there while there is something, or while it is what is shown.
        if (search != null && (todo > 0 || todoOnly)) PocketGlassSurface(onClick = taps.then { search.stashTodoOnly = !search.stashTodoOnly }, shape = CircleShape,
            modifier = Modifier.size(48.dp).testTag("stash-todo-toggle").semantics {
                contentDescription = tr(if (todoOnly) "显示全部灵感" else "只看待办"); stateDescription = tr(if (todoOnly) "已开启" else "未开启") }) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                PTapIcon(PocketIcons.Checklist, taps.count, Modifier.size(21.dp), tint = if (todoOnly) Pocket.colors.accent else Pocket.ink)
            }
        }
        if (search != null) PocketGlassSurface(onClick = { search.stashExpanded = !search.stashExpanded }, shape = CircleShape,
            modifier = Modifier.size(48.dp).testTag("stash-search-toggle").semantics { contentDescription = tr(if (search.stashExpanded) "收起搜索" else "搜索灵感") }) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { PToggleGlyph(HomeGlyphs.SearchClose, search.stashExpanded, Modifier.size(21.dp), tint = Pocket.ink) }
        }
    }
}

/** To-dos not yet done, in notes that are themselves still open. */
internal fun stashOpenTasks(notes: List<StashNote>): Int =
    notes.sumOf { note -> if (note.status == StashStatus.Done) 0 else StashText.tasks(note.body).count { !it.done } }

/** The `#词` being written at the end of the quick line, without its `#`; null when the line does not end in one. */
internal fun stashTagBeingWritten(text: String): String? = Regex("""(?:^|\s)#([\p{L}\p{N}_/-]{0,23})$""").find(text)?.groupValues?.get(1)

/**
 * The line at the foot of the page that a thought is written into. Sending keeps it as a note at once, with no title,
 * place or status to choose. With the mark at its head on, what is written is kept as to-dos, one for every line. While
 * the line is empty its last button opens a full page instead.
 */
@Composable
internal fun StashQuickBar(text: String, onText: (String) -> Unit, onSave: () -> Unit, onExpand: () -> Unit, modifier: Modifier = Modifier,
    todo: Boolean = false, onTodo: (Boolean) -> Unit = {}) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val ready = text.isNotBlank()
    val taps = rememberPTaps()
    val todoFill by animateColorAsState(if (todo) c.accentSoft else Color.Transparent, PocketMotion.color<Color>().orSnap(motion), label = "quick-todo")
    PSurface(modifier.fillMaxWidth().shadow(10.dp, PocketRadii.panel, ambientColor = c.ink.copy(alpha = .08f), spotColor = c.ink.copy(alpha = .10f)).testTag("stash-quick"),
        PocketRadii.panel, c.surface, border = BorderStroke(1.dp, c.line.copy(alpha = .7f))) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 4.dp), verticalAlignment = Alignment.Bottom) {
            Box(Modifier.size(PocketSpace.touch).testTag("stash-quick-todo")
                .pocketToggleable(todo, role = Role.Switch, pressedScale = .9f) { on -> taps.then { onTodo(on) }() }
                .semantics { contentDescription = tr("记成待办") }, contentAlignment = Alignment.Center) {
                Box(Modifier.size(36.dp).clip(CircleShape).background(todoFill), contentAlignment = Alignment.Center) {
                    PTapIcon(PocketIcons.Checklist, taps.count, Modifier.size(20.dp), tint = if (todo) c.accent else c.inkMuted)
                }
            }
            PTextField(text, onText, Modifier.weight(1f).padding(horizontal = 4.dp, vertical = 11.dp).testTag("stash-quick-field"),
                placeholder = if (todo) "要做的事，一行一件" else "想到什么，记一笔", minLines = 1, maxLines = 5, bare = true,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Default), keyboardActions = KeyboardActions.Default)
            PSwap(ready, Modifier.size(PocketSpace.touch), label = "quick-action") { written ->
                if (written) Box(Modifier.size(PocketSpace.touch).testTag("stash-quick-save")
                    .pocketPressable(true, Role.Button, pressedScale = .9f, highlight = false, haptic = PocketHaptic.Confirm, onClick = onSave)
                    .semantics { contentDescription = tr("记下") }, contentAlignment = Alignment.Center) {
                    Box(Modifier.size(38.dp).clip(CircleShape).background(c.solid), contentAlignment = Alignment.Center) {
                        PIcon(PocketIcons.ArrowUpward, null, Modifier.size(18.dp), c.onSolid)
                    }
                }
                else PIconButton(PocketIcons.OpenInFull, "写一整页", onExpand, Modifier.testTag("stash-quick-expand"))
            }
        }
    }
}

/** What was just deleted can be asked back for a few seconds; after that it is gone. */
internal const val StashUndoMillis = 6_000L

@Composable
internal fun StashUndoBar(count: Int, onUndo: () -> Unit, modifier: Modifier = Modifier) {
    PSurface(modifier.fillMaxWidth().testTag("stash-undo"), RoundedCornerShape(14.dp), Pocket.colors.fillStrong) {
        Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            PText("已删除 $count 条灵感", Modifier.weight(1f), style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted)
            PTextAction("撤销", onUndo, Modifier.testTag("stash-undo-action"))
        }
    }
}

/**
 * One to-do of a note on the list. Only the box ticks it (with a finger's room around it); a tap on the words is a tap
 * on the card and opens the note, the way a tap anywhere else on it does. A long press is the card's own (it starts
 * choosing several), and while several are being chosen a tap on the box chooses the card too.
 */
/** How far past its box, on either side, a to-do's tick takes a tap. */
private val StashTaskReach = 10.dp

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun StashTaskRow(note: Int, task: StashTask, now: Long, selecting: Boolean, onToggle: () -> Unit, onCard: () -> Unit, onLongClick: () -> Unit) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val haptics = rememberPocketHaptics()
    val ink by animateColorAsState(if (task.done) c.inkFaint else c.ink, PocketMotion.color<Color>().orSnap(motion), label = "task-ink")
    Row(Modifier.fillMaxWidth().heightIn(min = 34.dp).height(IntrinsicSize.Min).testTag("stash-task-row-$note-${task.line}"), verticalAlignment = Alignment.CenterVertically) {
        // The box stands where it always stood, at the edge of the words above it; the room around it reaches into the
        // card's own margin on one side and up to the words on the other.
        Box(Modifier.fillMaxHeight()
            .layout { measurable, constraints ->
                val reach = StashTaskReach.roundToPx()
                val placeable = measurable.measure(constraints)
                layout(placeable.width - reach, placeable.height) { placeable.place(-reach, 0) }
            }
            .width(18.dp + StashTaskReach * 2).clip(RoundedCornerShape(10.dp))
            .combinedClickable(role = Role.Checkbox, onLongClick = onLongClick, onLongClickLabel = tr("选择"), onClick = {
                if (selecting) onCard() else { haptics.perform(if (task.done) PocketHaptic.ToggleOff else PocketHaptic.ToggleOn); onToggle() }
            })
            .semantics { toggleableState = if (task.done) ToggleableState.On else ToggleableState.Off; contentDescription = task.text }
            .testTag("stash-task-$note-${task.line}"), contentAlignment = Alignment.Center) {
            PCheck(task.done, null, box = 18.dp, touch = 20.dp)
        }
        PText(task.text, Modifier.weight(1f).padding(start = 1.dp), style = Pocket.type.body.copy(textDecoration = if (task.done) TextDecoration.LineThrough else null),
            color = ink, maxLines = 2, overflow = TextOverflow.Ellipsis, translate = false)
        task.due?.takeIf { !task.done }?.let { due -> StashDue(due, now, Modifier.padding(start = 9.dp).testTag("stash-task-due-$note-${task.line}")) }
    }
}

/** When something is to be brought up again: a small bell and the time, in the warning colour once that time has passed. */
@Composable
internal fun StashDue(due: java.time.LocalDateTime, now: Long, modifier: Modifier = Modifier) {
    val c = Pocket.colors
    val at = remember(now / 60_000) { StashRemind.local(now) }
    val late = due.isBefore(at)
    Row(modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        PIcon(PocketIcons.NotificationsNone, null, Modifier.size(12.dp), tint = if (late) c.danger else c.inkFaint)
        PText(StashRemind.label(due, at), style = Pocket.type.caption, color = if (late) c.danger else c.inkFaint, maxLines = 1)
    }
}

/** What a note keeps, small, under its words: its pictures, and a mark for each recording or document. */
@Composable
private fun StashKept(note: Int, kept: List<StashAttachment>) {
    val stash = LocalStash.current
    val c = Pocket.colors
    val pictures = remember(kept, stash) { kept.filter { it.kind == StashAttachmentKind.Image }.mapNotNull { stash?.store?.asset(it.path) } }
    val others = kept.filter { it.kind != StashAttachmentKind.Image }
    if (pictures.isEmpty() && others.isEmpty()) return
    Row(Modifier.fillMaxWidth().padding(top = 2.dp).testTag("stash-kept-$note"), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        pictures.take(3).forEach { file ->
            Box(Modifier.size(52.dp).clip(RoundedCornerShape(10.dp)).background(c.sunken)) { LocalImage(file, file.name, 160, Modifier.fillMaxSize(), crop = true) }
        }
        if (pictures.size > 3) PText("+${pictures.size - 3}", style = Pocket.type.caption, color = c.inkMuted)
        others.take(2).forEach { kept ->
            Row(Modifier.weight(1f, fill = false).clip(RoundedCornerShape(8.dp)).background(c.sunken).padding(horizontal = 8.dp, vertical = 5.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                PIcon(if (kept.kind == StashAttachmentKind.Audio) PocketIcons.Mic else PocketIcons.Link, null, Modifier.size(13.dp), tint = c.inkMuted)
                PText(kept.label.ifBlank { if (kept.kind == StashAttachmentKind.Audio) "录音" else "附件" }, style = Pocket.type.caption, color = c.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = kept.label.isBlank())
            }
        }
        if (others.size > 2) PText("+${others.size - 2}", style = Pocket.type.caption, color = c.inkMuted)
    }
}

/**
 * One note on the list, read as it was written: its words first, then its to-dos (each ticked where it stands), then
 * when, where it belongs and what is happening to it. The mark at the end ticks the note off; a note that is to-dos and
 * nothing else has no such mark, because its last to-do finishes it. A long press starts choosing several.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun StashCard(note: StashNote, s: PocketState, chats: Map<String, ChatEntity>, now: Long, selected: Boolean, selecting: Boolean,
    pending: Boolean, modifier: Modifier = Modifier, onClick: () -> Unit, onLongClick: () -> Unit, onDone: (Boolean) -> Unit,
    onTask: (Int) -> Unit = {}, openOnly: Boolean = false) {
    val context = LocalContext.current
    val c = Pocket.colors
    val done = note.status == StashStatus.Done
    val tasks = remember(note.body) { StashText.tasks(note.body) }
    val prose = remember(note.body, tasks) { if (tasks.isEmpty()) note.body else StashText.prose(note.body) }
    val kept = remember(note.body) { StashText.attachments(note.body) }
    // The pictures are shown themselves, so the words do not name them.
    val words = remember(prose, note.title) { note.title.ifBlank { StashText.preview(prose, skipFirst = false, pictures = false) } }
    val more = remember(prose, note.title) { if (note.title.isBlank()) "" else StashText.preview(prose, skipFirst = false, pictures = false) }
    // Where only what is left to do is shown, what has been done stays out of the way.
    val listed = remember(tasks, openOnly) { if (openOnly) tasks.filter { !it.done } else tasks }
    val limit = if (openOnly) 8 else 6
    // To-dos and nothing else: their own boxes are the note's, and the last of them finishes it.
    val single = tasks.isNotEmpty() && words.isBlank() && more.isBlank()
    val live = note.links.lastOrNull()?.let { link -> chats[link.chat]?.let { chat -> link to homeChatStatus(s, chat) } }
    Row(modifier.fillMaxWidth().padding(horizontal = 6.dp, vertical = 4.dp).clip(PocketRadii.card)
        .background(if (selected) c.accentSoft.copy(alpha = .5f) else c.surface)
        .combinedClickable(onClick = onClick, onLongClick = onLongClick, onLongClickLabel = tr("选择"), role = Role.Button)
        .semantics { stateDescription = tr(listOfNotNull(note.status.label, "已选中".takeIf { selected }).joinToString("，")) }
        .testTag("stash-row-${note.id}").padding(start = 14.dp, end = 4.dp, top = 12.dp, bottom = 12.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Column(Modifier.weight(1f).graphicsLayer { alpha = if (done) .55f else 1f }, verticalArrangement = Arrangement.spacedBy(4.dp)) {
            if (words.isNotBlank()) PText(words, style = Pocket.type.body, maxLines = 3, overflow = TextOverflow.Ellipsis, translate = false)
            else if (tasks.isEmpty() && kept.isEmpty()) PText("无标题", style = Pocket.type.body)
            if (more.isNotBlank()) PText(more, style = Pocket.type.bodySmall, color = c.inkMuted, maxLines = 2, overflow = TextOverflow.Ellipsis, translate = false)
            if (listed.isNotEmpty()) Column(Modifier.fillMaxWidth().testTag("stash-tasks-${note.id}")) {
                listed.take(limit).forEach { task -> StashTaskRow(note.id, task, now, selecting, { onTask(task.line) }, onClick, onLongClick) }
                if (listed.size > limit) PText("还有 ${listed.size - limit} 项", Modifier.padding(start = 29.dp, top = 2.dp), style = Pocket.type.caption, color = c.inkFaint)
            }
            StashKept(note.id, kept)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (note.pinned) PIcon(PocketIcons.PushPin, "已置顶", Modifier.size(12.dp), tint = c.inkMuted)
                val meta = listOfNotNull(stashWhen(note.created, now).takeIf(String::isNotBlank), note.project?.let(::projectName)?.let { "@$it" },
                    "待办 ${tasks.count { it.done }}/${tasks.size}".takeIf { tasks.size > 1 }).joinToString(" · ")
                PText(meta, Modifier.weight(1f, fill = false), style = Pocket.type.caption, color = c.inkFaint, maxLines = 1, overflow = TextOverflow.Ellipsis)
                note.remind?.takeIf { !done }?.let { at -> StashDue(StashRemind.local(at), now, Modifier.testTag("stash-due-${note.id}")) }
                // "收集" is what every note starts as; only a note that has moved on says so.
                if (note.status in setOf(StashStatus.Ready, StashStatus.Doing)) StashStatusBadge(note.status)
            }
            if (live != null || pending) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                if (pending) { PSpinner(Modifier.size(11.dp), 1.5.dp); PText("等电脑上的 AI 处理", style = Pocket.type.caption, color = c.inkMuted) }
                if (live != null) {
                    val (link, status) = live
                    Box(Modifier.size(6.dp).background(if (status == "inProgress") c.accent else c.inkFaint, CircleShape))
                    PText("${context.stateLabel(status)} · ${chats[link.chat]?.title?.ifBlank { null } ?: link.title}", style = Pocket.type.caption,
                        color = c.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
                }
            }
        }
        // A list whose to-dos are all ticked but which was left open (it was ticked before it was only a list) can still be finished.
        if (selecting || !single || (!done && tasks.none { !it.done })) Box(Modifier.size(PocketSpace.touch), contentAlignment = Alignment.Center) {
            if (selecting) PCheck(selected, null)
            else PCheck(done, onDone, Modifier.testTag("stash-done-${note.id}").semantics { contentDescription = tr(if (done) "标为未完成" else "标为已完成") })
        } else Spacer(Modifier.width(10.dp))
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun StashWelcome(onWidget: (() -> Unit)?, onTile: (() -> Unit)?, onDismiss: () -> Unit) {
    PCard(Modifier.fillMaxWidth().padding(horizontal = 6.dp, vertical = 6.dp).testTag("stash-welcome")) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            PText("想到就记", style = Pocket.type.titleSmall)
            PText("在下面写一句，发出去就存好了，不用起标题，也不用想放哪里。之后可以让电脑上的 Codex 帮你说清楚，再交给某个项目去做。",
                style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted)
            PText("不打开 Pocket 也能记：把小组件放到桌面，或者用快捷设置里的磁贴、别的 App 的“分享”。", style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (onWidget != null) PButton("添加到桌面", onWidget, Modifier.testTag("stash-add-widget"), kind = PButtonKind.Secondary)
                if (onTile != null) PButton("添加磁贴", onTile, kind = PButtonKind.Secondary)
                PButton("知道了", onDismiss, Modifier.testTag("stash-welcome-dismiss"), kind = PButtonKind.Secondary)
            }
        }
    }
}

/** The projects scroll; typing a directory and unlinking stay in reach below them however many there are. */
@Composable
internal fun StashProjectPicker(projects: List<String>, current: String?, onDismiss: () -> Unit, onChoose: (String?) -> Unit) {
    var typed by remember { mutableStateOf("") }
    PSheet("关联项目", onDismiss, subtitle = "记下这个项目，实施时默认用它", maxHeightFraction = .7f) {
        LazyColumn(Modifier.fillMaxWidth().weight(1f, fill = false).padding(horizontal = 14.dp).testTag("stash-projects"), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            items(projects, key = { it }) { project ->
                PRow(projectName(project), { onChoose(project) }, Modifier.testTag("stash-project:$project"), subtitle = project, icon = PocketIcons.Folder, selected = project == current)
            }
        }
        Column(Modifier.fillMaxWidth().padding(horizontal = 14.dp).padding(top = 4.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            PTextField(typed, { typed = it }, Modifier.testTag("stash-project-typed"), placeholder = "或输入项目目录", singleLine = true,
                trailing = if (typed.isNotBlank()) ({ PIconButton(PocketIcons.Check, "使用这个目录", { onChoose(typed.trim()) }) }) else null)
            if (current != null) PRow("取消关联", { onChoose(null) }, Modifier.testTag("stash-project-clear"), icon = PocketIcons.Close)
        }
    }
}
