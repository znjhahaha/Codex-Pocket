package dev.codexpocket.app.ui

import dev.codexpocket.app.R
import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.wire.WireException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/** What the import page asks of the computer, and where it takes the reader. */
internal class HistoryImportActions(
    val list: suspend (agent: String, cursor: String?) -> HistoryPage,
    val import: suspend (agent: String, session: HistorySession) -> String,
    val explain: (Exception) -> String,
    /** The conversations are read again once the sessions asked for are brought in. */
    val refresh: () -> Unit,
    /** Opens a conversation that is here already. */
    val open: (ThreadKey) -> Unit,
)

/** Where a session already stands here, in a word; none for one that is not here yet unless [mixed] lists both kinds. */
internal fun historySource(session: HistorySession, mixed: Boolean): String? = when {
    session.member != null -> "小组成员 ${session.member}"
    session.team != null -> "小组「${session.team}」的主会话"
    session.here -> "已在 Pocket"
    mixed -> "未导入"
    else -> null
}

private fun unsupported(e: Exception) = (e as? WireException)?.code in setOf("unsupported", "unsupported_method", "method_not_found", "-32601")

/**
 * The sessions an agent keeps of its own, begun in its command line or anywhere else, to bring into Pocket. They are
 * narrowed by project, by how recent and by words; as many as are chosen are brought in one after another, and each
 * goes on here in the same session it was in.
 */
@Composable
internal fun HistoryImportPage(s: PocketState, initialAgent: String, actions: HistoryImportActions, onDismiss: () -> Unit) {
    val c = Pocket.colors
    val scope = rememberCoroutineScope()
    // The agents it may be asked of: those the computer can run. Whether one keeps sessions to list is its own to say.
    val agents = remember(s.agents, initialAgent) {
        s.agents.filter { it.installed && it.reason != AgentUnavailableException.AdapterMissing }.map { it.id }.let { if (initialAgent in it) it else listOf(initialAgent) + it }
    }
    var agent by rememberSaveable { mutableStateOf(initialAgent) }
    val agentName = s.agentName(agent)
    var sessions by remember(agent) { mutableStateOf(emptyList<HistorySession>()) }
    var next by remember(agent) { mutableStateOf<String?>(null) }
    var store by remember(agent) { mutableStateOf("") }
    var loading by remember(agent) { mutableStateOf(true) }
    var error by remember(agent) { mutableStateOf<String?>(null) }
    var chosen by rememberSaveable(agent) { mutableStateOf(emptyList<String>()) }
    var project by rememberSaveable(agent) { mutableStateOf<String?>(null) }
    var span by rememberSaveable { mutableStateOf(HistorySpan.All) }
    var query by rememberSaveable { mutableStateOf("") }
    var showHere by rememberSaveable { mutableStateOf(false) }
    // While sessions are being brought in: how many are done of how many.
    var progress by remember { mutableStateOf<Pair<Int, Int>?>(null) }
    var outcome by remember(agent) { mutableStateOf<HistoryOutcome?>(null) }
    val importing = progress != null

    // Why the agent would not, in its own name: the computer's words for an agent are of whichever conversation is open.
    fun said(e: Exception): String = when {
        unsupported(e) -> "$agentName 没有提供可导入的历史会话"
        (e as? WireException)?.code == "agent_busy" -> "$agentName 正在做事，等它这一轮做完再试"
        else -> actions.explain((e as? WireException)?.let { AgentUnavailableException.from(agentName, it) } ?: e)
    }
    suspend fun read(more: Boolean) {
        loading = true; error = null
        try {
            val page = actions.list(agent, if (more) next else null)
            sessions = if (more) (sessions + page.sessions).distinctBy { it.sessionId } else page.sessions
            next = page.next; store = page.store
        } catch (cancelled: CancellationException) { throw cancelled }
        catch (e: Exception) { error = said(e) }
        finally { loading = false }
    }
    LaunchedEffect(agent, s.online) { if (s.online) read(false) else loading = false }

    val now = remember(sessions) { System.currentTimeMillis() / 1000 }
    val projects = remember(sessions) { historyProjects(sessions) }
    val shown = remember(sessions, project, span, query, showHere, now) { historyShown(sessions, project, span, query, showHere, now) }
    val picked = chosen.toSet()
    val choosable = shown.filterNot { it.here }
    val allShownChosen = choosable.isNotEmpty() && choosable.all { it.sessionId in picked }
    val toImport = sessions.filter { it.sessionId in picked && !it.here }

    fun start() {
        if (toImport.isEmpty() || importing) return
        val batch = toImport
        outcome = null
        scope.launch {
            var brought = 0
            val failed = mutableListOf<String>()
            try {
                batch.forEachIndexed { index, session ->
                    progress = index to batch.size
                    try { actions.import(agent, session); brought++ }
                    catch (cancelled: CancellationException) { throw cancelled }
                    catch (e: Exception) { failed += said(e) }
                }
            } finally {
                progress = null
                outcome = HistoryOutcome(brought, failed)
                chosen = emptyList()
                actions.refresh()
            }
            read(false)
        }
    }

    PocketPageOverlay("导入历史会话", { if (!importing) onDismiss() }) {
        Column(Modifier.fillMaxSize().background(c.bg).testTag("history-import")) {
            CreationHeader("导入 $agentName 历史会话", PocketIcons.Close, !importing, onDismiss)
            if (agents.size > 1) LazyRow(Modifier.fillMaxWidth().selectableGroup().testTag("history-agents"),
                contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                items(agents, key = { it }) { id ->
                    PPill(s.agentName(id), agent == id, { if (!importing) agent = id }, Modifier.testTag("history-agent:$id"), enabled = !importing)
                }
            }
            Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(top = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                PocketSearch(query, { query = it }, "搜索标题或目录")
                // How recent, then which project: the projects are those the sessions read so far were in.
                LazyRow(Modifier.fillMaxWidth().selectableGroup().testTag("history-spans"), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    items(HistorySpan.entries, key = { it.name }) { value ->
                        PPill(value.label, span == value, { span = value }, Modifier.testTag("history-span:${value.name}"))
                    }
                }
                if (projects.size > 1) LazyRow(Modifier.fillMaxWidth().selectableGroup().testTag("history-projects"), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    item(key = "all") { PPill("全部项目", project == null, { project = null }, Modifier.testTag("history-project-all")) }
                    items(projects, key = { historyPlace(it) }) { cwd ->
                        PPill(projectName(cwd), project != null && historyPlace(project!!) == historyPlace(cwd), { project = cwd },
                            Modifier.widthIn(max = 200.dp).testTag("history-project:${historyPlace(cwd)}"))
                    }
                }
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    PCheck(allShownChosen, { all -> chosen = if (all) (chosen + choosable.map { it.sessionId }).distinct() else chosen - choosable.map { it.sessionId }.toSet() },
                        Modifier.testTag("history-select-all"), enabled = !importing && choosable.isNotEmpty())
                    PText("全选", Modifier.weight(1f), style = Pocket.type.label)
                    if (picked.isNotEmpty()) PText("已选 ${toImport.size} 个", Modifier.padding(end = 8.dp), style = Pocket.type.labelSmall, color = c.inkMuted)
                    PText("显示已在 Pocket 的", style = Pocket.type.labelSmall, color = c.inkMuted)
                    PSwitch(showHere, { showHere = it }, Modifier.padding(start = 8.dp).testTag("history-show-here"))
                }
            }
            val list = rememberLazyListState()
            LazyColumn(Modifier.weight(1f).fillMaxWidth().testTag("history-list")
                .scrollEdgeFade({ list.canScrollBackward }, { list.canScrollForward }), state = list,
                contentPadding = PaddingValues(start = 10.dp, end = 16.dp, bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                when {
                    !s.online -> item(key = "offline") { HistoryNote(stringResource(R.string.offline_error)) }
                    error != null -> item(key = "error") {
                        Column(Modifier.fillMaxWidth().padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            PText(error.orEmpty(), Modifier.testTag("history-error"), style = Pocket.type.bodySmall, color = c.danger)
                            PocketButton("重试", { scope.launch { read(false) } }, secondary = true, enabled = !loading)
                        }
                    }
                    loading && sessions.isEmpty() -> item(key = "loading") {
                        Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            PocketLoader()
                            PText("正在读取 $agentName 的会话…", style = Pocket.type.bodySmall, color = c.inkMuted)
                        }
                    }
                    sessions.isEmpty() -> item(key = "none") { HistoryNote("$agentName 还没有会话") }
                    shown.isEmpty() -> item(key = "filtered") { HistoryNote("没有符合条件的会话") }
                }
                items(shown, key = { it.sessionId }) { session ->
                    HistoryRow(session, session.sessionId in picked, !importing, historySource(session, showHere),
                        onToggle = { chosen = if (session.sessionId in picked) chosen - session.sessionId else chosen + session.sessionId },
                        onOpen = session.threadId?.takeIf { store.isNotBlank() && s.computerId.isNotBlank() }?.let { thread ->
                            { actions.open(ThreadKey(s.computerId, store, thread)) }
                        })
                }
                if (next != null && error == null && s.online) item(key = "more") {
                    Box(Modifier.fillMaxWidth().padding(vertical = 12.dp), contentAlignment = Alignment.Center) {
                        PocketButton(if (loading) "正在读取…" else "加载更早的会话", { scope.launch { read(true) } }, Modifier.testTag("history-more"),
                            secondary = true, enabled = !loading && !importing)
                    }
                }
            }
            Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(top = 8.dp, bottom = 16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                outcome?.let { done ->
                    if (done.brought > 0) PText("已导入 ${done.brought} 个会话，可在对话列表里找到", Modifier.padding(horizontal = 12.dp).testTag("history-brought"),
                        style = Pocket.type.bodySmall, color = c.positive)
                    done.failed.distinct().firstOrNull()?.let { why ->
                        PText("${done.failed.size} 个没有导入：$why", Modifier.padding(horizontal = 12.dp).testTag("history-failed"),
                            style = Pocket.type.bodySmall, color = c.danger)
                    }
                }
                PText("导入后在 Pocket 和命令行都能接着聊，但别同时在两边聊", Modifier.padding(horizontal = 12.dp), style = Pocket.type.bodySmall, color = c.inkMuted)
                val label = progress?.let { (done, all) -> "正在导入 ${done + 1}/$all…" }
                    ?: if (toImport.isEmpty()) "选择要导入的会话" else "导入 ${toImport.size} 个会话"
                CreationSubmit(label, importing, !importing && s.online && toImport.isNotEmpty(), Modifier.testTag("history-submit")) { start() }
            }
        }
    }
}

@Composable
private fun HistoryNote(text: String) {
    PText(text, Modifier.fillMaxWidth().padding(12.dp).testTag("history-note"), style = Pocket.type.body, color = Pocket.colors.inkMuted)
}

/**
 * One session: whether it is chosen, what it is called, the project it was in and when it last changed, and where it
 * stands here. One that is here already is not chosen but opened.
 */
@Composable
private fun HistoryRow(session: HistorySession, chosen: Boolean, enabled: Boolean, source: String?, onToggle: () -> Unit, onOpen: (() -> Unit)?) {
    val c = Pocket.colors
    val time = remember(session.updatedAt) { homeRelativeTime(session.updatedAt * 1000, System.currentTimeMillis()) }.orEmpty()
    val place = listOf(projectName(session.cwd), time).filter(String::isNotBlank).joinToString(" · ")
    val act = if (session.here) Modifier.pocketPressable(enabled && onOpen != null, Role.Button, pressedScale = .985f) { onOpen?.invoke() }
        else Modifier.pocketToggleable(chosen, enabled, Role.Checkbox, pressedScale = .985f) { onToggle() }
    Row(Modifier.fillMaxWidth().heightIn(min = 60.dp).clip(PocketRadii.control).then(act).testTag("history-session:${session.sessionId}")
        .padding(end = 6.dp, top = 4.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        if (session.here) Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
            PIcon(PocketIcons.CheckCircle, null, Modifier.size(20.dp), tint = c.positive)
        } else PCheck(chosen, null, enabled = enabled)
        Column(Modifier.weight(1f)) {
            if (session.title.isBlank()) PText("未命名会话", style = Pocket.type.body, color = c.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis)
            else PText(session.title, style = Pocket.type.body, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
            PText(place, style = Pocket.type.caption, color = c.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
        }
        if (source != null) PBadge(source, Modifier.widthIn(max = 140.dp), tone = if (session.here) PTone.Positive else PTone.Neutral, dense = true)
    }
}
