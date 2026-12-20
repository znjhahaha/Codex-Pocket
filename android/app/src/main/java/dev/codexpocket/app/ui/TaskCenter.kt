package dev.codexpocket.app.ui

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import kotlinx.coroutines.*

internal class TaskActions(val repo: PocketRepository) {
    var show by mutableStateOf(false)
    var next by mutableStateOf<Follow?>(null)
    fun send() {
        val follow = next
        next = null
        if (follow == null) repo.send() else repo.continueTask(follow)
    }
}
internal val LocalTasks = staticCompositionLocalOf<TaskActions?> { null }
internal val LocalTaskChat = compositionLocalOf<ChatEntity?> { null }
internal val LocalTaskLocations = compositionLocalOf<ExecutionLocations?> { null }

internal enum class Lane(val title: String) {
    Pending("需要你处理"), Active("正在进行"), Review("等待验收"), Following("跟进中"), Done("已完成")
}

internal data class TaskRow(val lane: Lane, val chat: ChatEntity?, val follow: Follow?, val action: String,
    val done: Int = 0, val total: Int = 0) {
    val cwd get() = follow?.project ?: chat?.cwd.orEmpty()
    val title get() = follow?.title ?: chat?.title.orEmpty()
}

internal fun taskRows(s: PocketState, records: Collection<Follow>, cached: (ThreadKey) -> NativeTimeline?): List<TaskRow> {
    val rows = mutableListOf<TaskRow>()
    val remaining = records.filter { it.thread.computerId == s.computerId }.toMutableList()
    val chats = s.chats.associateBy { it.key }
    for (chat in chats.values) {
        val status = homeChatStatus(s, chat)
        if (status != "pending" && status != "inProgress") continue
        val timeline = if (s.selected?.key == chat.key) s.timeline else cached(chat.key)
        val active = timeline?.activeTurn
        val pending = status == "pending"
        val approval = s.approvals.firstOrNull { it.runtimeId == chat.runtimeId && it.threadId == chat.key.nativeId && approvalNeedsAction(s, it) }
        val turn = approval?.params?.string("turnId")?.takeIf { it.isNotBlank() } ?: active
        val followed = remaining.firstOrNull { it.thread == chat.key && it.turns.last() == turn && !it.ended }
        if (followed != null) remaining.remove(followed)
        val items = timeline?.items?.values.orEmpty().filter { it.turnId == turn }
        val plan = items.lastOrNull { it.type == "turn/plan/updated" }?.let(::nativePlan)
        val action = when {
            pending -> if (approval != null && !approval.method.contains("UserInput")) "等待审批" else "等待回答"
            else -> plan?.activeStep?.text ?: items.asReversed().firstNotNullOfOrNull {
                NativeActivityPresentation.codexAppLabel(it, NativeActivityPresentation.state(it))
                    ?.takeIf { label -> label.icon == CodexAppActivityIcon.UpNext }?.text
            } ?: items.lastOrNull { !it.complete && it.type in setOf("commandExecution","fileChange","mcpToolCall","webSearch") }
                ?.let { NativeActivityPresentation.describe(it).title.takeIf(String::isNotBlank) } ?: "运行中"
        }
        rows += TaskRow(if (pending) Lane.Pending else Lane.Active, chat, followed, action,
            plan?.completed ?: 0, plan?.steps?.size ?: 0)
    }
    remaining.forEach { task ->
        val lane = when { task.accepted -> Lane.Done; task.ended -> Lane.Review; else -> Lane.Following }
        rows += TaskRow(lane, chats[task.thread], task, "")
    }
    return rows.sortedBy { it.lane }
}

@Composable
internal fun TaskCenter(actions: TaskActions, state: PocketState, open: (ChatEntity) -> Unit) {
    val repo = actions.repo
    val follows by repo.projects.tasks.collectAsState()
    val rows = taskRows(state, follows.values, repo::taskTimeline)
    val locations = LocalTaskLocations.current
    val others = locations?.directory?.collectAsState()?.value?.targets.orEmpty().filter { it.id != repo.projects.location }
    val context = LocalContext.current
    val cache = remember { context.getSharedPreferences("pocket-last-work", 0) }
    var filter by remember { mutableStateOf<String?>(null) }
    PSheet("任务中心", { actions.show = false }, maxHeightFraction = .92f) {
        val projects = rows.map { it.cwd }.distinct()
        if (projects.size > 1 || filter != null) Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            PocketPill("全部项目", filter == null, { filter = null })
            projects.forEach { path -> PocketPill(projectName(path).ifBlank { "无项目" }, filter == path, { filter = path }) }
        }
        LazyColumn(Modifier.weight(1f, false), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            if (rows.isEmpty()) item { PText("暂无需要跟进的任务", color = Pocket.colors.inkMuted) }
            rows.filter { filter == null || filter == it.cwd }.groupBy { it.lane }.forEach { (lane, group) ->
                item { PText(lane.title, style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted) }
                items(group, key = { it.follow?.id ?: it.chat!!.key.encoded }) { row ->
                    TaskCard(row, state, repo) { link ->
                        row.chat?.let { actions.next = if (link) row.follow else null; actions.show = false; open(it) }
                    }
                }
            }
            if (others.isNotEmpty()) item { PText("其他设备", style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted) }
            items(others) { target ->
                val time = cache.getLong(target.id, 0)
                val whenRead = if (time == 0L) "" else android.text.format.DateUtils.getRelativeTimeSpanString(time).toString()
                PRow(target.label, { actions.show = false; locations?.select(target.id) },
                    subtitle = listOf(cache.getString("work:" + target.id, "").orEmpty(), whenRead).filter { it.isNotBlank() }.joinToString(" · "))
            }
        }
    }
}

@Composable
private fun TaskCard(row: TaskRow, state: PocketState, repo: PocketRepository, open: (Boolean) -> Unit) {
    val task = row.follow
    val scope = rememberCoroutineScope()
    var summary by remember(task) { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    PCard(Modifier.pocketResize()) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            PText(projectName(row.cwd).ifBlank { "无项目" }, Modifier.weight(1f), style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted)
            if (row.total > 0) PText("${row.done} / ${row.total}", style = Pocket.type.labelSmall)
        }
        PText(row.title, maxLines = 3, translate = false)
        if (row.action.isNotBlank()) PText(row.action, style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted)
        if (row.total > 0) PLinearProgress(row.done.toFloat() / row.total, Modifier.fillMaxWidth())
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (row.chat != null) PTextAction("查看会话", { open(false) })
            if (task != null && task.ended) {
                if (!task.accepted && row.chat != null && homeChatStatus(state, row.chat) !in setOf("inProgress","pending","unknown"))
                    PTextAction("继续", { open(true) })
                PTextAction(if (task.accepted) "重新打开" else "确认完成", { repo.projects.accept(task, !task.accepted) })
            }
            // The summary is written by a Codex of the computer's own: it is not offered for another agent's conversation.
            if (task != null && row.chat != null && row.chat.isCodex && "tasks.summary.v1" in state.capabilities)
                PTextAction("AI 摘要", {
                    busy = true
                    scope.launch {
                        try { summary = repo.summarize(task) }
                        catch (e: CancellationException) { throw e }
                        catch (_: Exception) { summary = "摘要暂时不可用" }
                        finally { busy = false }
                    }
                }, enabled = !busy && state.online)
        }
        PExpand(busy || summary.isNotBlank()) {
            if (busy) PSpinner() else Column {
                PText("AI 摘要", style = Pocket.type.labelSmall)
                PText(summary, style = Pocket.type.bodySmall)
            }
        }
    }
}
