package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import androidx.compose.foundation.*
import androidx.compose.foundation.interaction.DragInteraction
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyItemScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalInputModeManager
import androidx.compose.ui.input.InputMode
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.R
import dev.codexpocket.app.data.*
import dev.codexpocket.wire.ExecutionTargetKind
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.collect
import java.text.DateFormat
import java.util.Date

internal enum class HomeTab(val label: Int) { Chats(R.string.v02_chats), Stash(R.string.v02_stash), Devices(R.string.v02_devices) }

@Composable
internal fun HomeNavigation(tab: HomeTab, attention: Int, onSelect: (HomeTab) -> Unit) = PocketHomeNavigation(tab, attention, onSelect = onSelect)

/** Scope state by paired computer and runtime before remembering the selected project. */
@Composable
internal fun ChatsHome(
    s: PocketState,
    onSelect: (ChatEntity) -> Unit,
    onNew: () -> Unit,
    onRefresh: (String, Boolean, Boolean) -> Unit,
    onPin: (ChatEntity) -> Unit,
    onArchive: (ChatEntity) -> Unit,
    runtimeFilter: String? = null,
    onScrollState: (Boolean) -> Unit = {},
    onAttention: () -> Unit = {},
    onEnsureDirectory: (String, Boolean) -> Unit = { search, archived -> onRefresh(search, archived, false) },
    content: HomeContentSearch? = null,
    // The sessions an agent has had without Pocket, to bring in: by the agent's id. None where the computer cannot.
    onImport: ((String) -> Unit)? = null,
) {
    val scopes = rememberSaveableStateHolder()
    scopes.SaveableStateProvider(homeScopeKey(s.computerId, runtimeFilter)) {
        var savedProject by rememberSaveable { mutableStateOf(emptyList<String>()) }
        val project = savedProject.takeIf { it.size == 2 }?.let { HomeProject(it[0], it[1]) }
        val selectProject: (HomeProject?) -> Unit = { savedProject = it?.let { p -> listOf(p.computerId, p.cwd) }.orEmpty() }
        // The members' own conversations are read in the one they are members of, and are not listed.
        val everyone = remember(s.chats, s.teamRooms, s.computerId) { s.listedChats() }
        // Whose conversations are shown: everyone's, or one agent's. It is offered once there are two agents' to tell apart.
        val agents = remember(everyone, s.computerId) { homeAgents(everyone, s.computerId) }
        var savedAgent by rememberSaveable { mutableStateOf<String?>(null) }
        val agent = savedAgent?.takeIf { it in agents }
        val listed = remember(everyone, agent) { if (agent == null) everyone else everyone.filter { it.agent == agent } }
        val projects = remember(listed, s.computerId, runtimeFilter, project) { homeProjects(listed, s.computerId, runtimeFilter, project) }
        var showProjects by rememberSaveable { mutableStateOf(false) }
        val projectStates = rememberSaveableStateHolder()
        Column(Modifier.fillMaxSize().padding(top = LocalHomeContentPadding.current.calculateTopPadding())) {
            HomeProjectChips(projects, project, selectProject, { showProjects = true })
            // Another project's conversations rise into place under the row, so the change is seen to answer the choice.
            val arrive = remember { androidx.compose.animation.core.Animatable(1f) }
            val arriveMotion = rememberPocketMotion()
            var arrived by remember { mutableStateOf(project?.id) }
            LaunchedEffect(project?.id) {
                if (arrived == project?.id) return@LaunchedEffect
                arrived = project?.id
                if (arriveMotion) { arrive.snapTo(0f); arrive.animateTo(1f, PocketMotion.enter()) }
            }
            Column(Modifier.weight(1f).fillMaxWidth().graphicsLayer { alpha = arrive.value; translationY = (1f - arrive.value) * 10.dp.toPx() }) {
                projectStates.SaveableStateProvider(project?.id ?: "all-projects") {
                    HomeProjectSessions(s, project, runtimeFilter, onSelect, onNew, onRefresh, onPin, onArchive,
                        onScrollState, onAttention, onClearProject = { selectProject(null) }, onEnsureDirectory = onEnsureDirectory, content = content,
                        listed = listed, agents = agents.takeIf { it.size > 1 }.orEmpty().map { it to s.agentName(it) }, agent = agent,
                        onAgent = { savedAgent = it }, onImport = onImport)
                }
            }
        }
        if (showProjects) HomeProjectsSheet(projects, project, { showProjects = false }) {
            selectProject(it)
            showProjects = false
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ColumnScope.HomeProjectSessions(
    s: PocketState, project: HomeProject?, runtimeFilter: String?, onSelect: (ChatEntity) -> Unit,
    onNew: () -> Unit, onRefresh: (String, Boolean, Boolean) -> Unit, onPin: (ChatEntity) -> Unit,
    onArchive: (ChatEntity) -> Unit, onScrollState: (Boolean) -> Unit, onAttention: () -> Unit, onClearProject: () -> Unit,
    onEnsureDirectory: (String, Boolean) -> Unit, content: HomeContentSearch?,
    // The conversations listed (those of [agent] where one is chosen), the agents to choose among (id, name), and the choice.
    listed: List<ChatEntity>, agents: List<Pair<String, String>>, agent: String?, onAgent: (String?) -> Unit,
    onImport: ((String) -> Unit)?,
) {
    var search by rememberSaveable { mutableStateOf("") }
    var archived by rememberSaveable { mutableStateOf(false) }
    // What was chosen by hand for a section ("o:id" opened, "c:id" closed) and how many of it were asked for ("n:id").
    var foldChoices by rememberSaveable { mutableStateOf(emptyList<String>()) }
    var askedCounts by rememberSaveable { mutableStateOf(emptyList<String>()) }
    var olderOpen by rememberSaveable { mutableStateOf(false) }
    var searchExpanded by rememberSaveable { mutableStateOf(false) }
    // The team of each conversation that has one, by the conversation.
    val teams = remember(s.teamRooms, s.computerId) { s.computerId?.let { computer -> s.teamRooms.associateBy { ThreadKey(computer, it.leadStore, it.leadThread) } }.orEmpty() }
    val chats = remember(listed, s.computerId, runtimeFilter, project, search, archived) {
        homeFilteredChats(listed, s.computerId, runtimeFilter, project, search, archived)
    }
    val statuses = remember(chats, s.online, s.runtimes, s.approvals, s.submittingApprovalKeys, s.questionDeliveries, s.commands, s.pendingQuestions, s.advanced.asyncQuestions, s.selected?.key, s.timeline.activeTurn, s.timeline.status) {
        chats.associate { it.key.encoded to homeChatStatus(s, it) }
    }
    val groups = remember(chats, statuses, project, search, archived) {
        if (project == null && search.isBlank() && !archived) homeOverviewGroups(chats, statuses, System.currentTimeMillis())
        else homeChatGroups(chats, statuses, search, archived)
    }
    val asked = remember(askedCounts) { askedCounts.associate { it.substringAfter(':') to (it.substringBefore(':').toIntOrNull() ?: 0) } }
    // Conversations taken out of their project (waiting, running, pinned) say which project they are from.
    val overview = project == null && search.isBlank() && !archived
    val attentionCount = questionAttentionCount(s)
    val runtimes = remember(s.runtimes) { s.runtimes.associateBy { it.id } }
    val canCreate = s.online && (s.supports(BrokerCapability.EnsureRuntime) || s.runtimes.any { (runtimeFilter == null || it.id == runtimeFilter) && s.supports("thread/start", it) })
    val listState = rememberLazyListState()
    val density = LocalDensity.current
    val enterScrollThreshold = with(density) { 48.dp.roundToPx() }
    val leaveScrollThreshold = with(density) { 8.dp.roundToPx() }
    var scrolledFromTop by remember { mutableStateOf(false) }
    val reportScrollState by rememberUpdatedState(onScrollState)
    LaunchedEffect(listState, enterScrollThreshold, leaveScrollThreshold) {
        snapshotFlow {
            when {
                listState.firstVisibleItemIndex > 0 || listState.firstVisibleItemScrollOffset >= enterScrollThreshold -> true
                listState.firstVisibleItemScrollOffset <= leaveScrollThreshold -> false
                else -> scrolledFromTop
            }
        }.distinctUntilChanged().collect { scrolledFromTop = it; reportScrollState(it) }
    }
    DisposableEffect(listState) { onDispose { reportScrollState(false) } }
    val keyboard = LocalSoftwareKeyboardController.current
    LaunchedEffect(listState, keyboard) {
        listState.interactionSource.interactions.collect { if (it is DragInteraction.Start) keyboard?.hide() }
    }
    val toggleSearch = { searchExpanded = !searchExpanded; if (!searchExpanded) keyboard?.hide(); Unit }
    val searchCoordinator = LocalHomeSearchCoordinator.current
    SideEffect { searchCoordinator?.expanded = searchExpanded }
    LaunchedEffect(searchCoordinator) {
        searchCoordinator?.requests?.collect { toggleSearch() }
    }
    // This value is restored with the project, so returning never resets its saved position.
    val filterKey = listOf(search, archived.toString())
    var previousFilterKey by rememberSaveable { mutableStateOf(filterKey) }
    LaunchedEffect(filterKey) {
        if (previousFilterKey != filterKey) { previousFilterKey = filterKey; listState.scrollToItem(0) }
    }
    val ensureDirectory by rememberUpdatedState(onEnsureDirectory)
    LaunchedEffect(search, archived, s.online) { if (s.online) { delay(350); ensureDirectory(search, archived) } }
    // What was said in conversations is the computer's to find; it waits out the typing itself.
    val contentSearch by rememberUpdatedState(content)
    LaunchedEffect(search, archived, content != null) { contentSearch?.search?.invoke(search, archived) }
    val contentRows = remember(content?.state, search, archived, s.computerId, runtimeFilter, project, agent) {
        homeContentMatches(content?.state, search, archived, s.computerId, runtimeFilter, project).filter { agent == null || it.agent == agent }
    }
    val contentShown = content != null && search.trim().let { it.codePointCount(0, it.length) >= ContentSearch.MIN_CHARACTERS } &&
        content.state.query == search.trim() && content.state.archived == archived
    val contentLoading = contentShown && content?.state?.loading == true
    var showInitialLoading by remember { mutableStateOf(false) }
    LaunchedEffect(s.directoryLoading, chats.isEmpty()) {
        showInitialLoading = false
        if (s.directoryLoading && chats.isEmpty()) { delay(150); showInitialLoading = true }
    }
    val motion = rememberPocketMotion()
    HomeLibraryHeader(archived, { archived = it }, chats.size,
        searching = searchExpanded, onSearch = toggleSearch.takeIf { searchCoordinator == null }, agents = agents, agent = agent, onAgent = onAgent)
    PExpand(searchExpanded) {
        Box(Modifier.padding(horizontal = 20.dp).padding(bottom = 8.dp)) { PocketSearch(search, { search = it }, stringResource(R.string.search_chats)) }
    }
    if (!searchExpanded && search.isNotBlank()) Box(Modifier.padding(horizontal = 20.dp).padding(bottom = 4.dp)) {
        PocketPill("搜索：$search", true, { searchExpanded = true })
    }
    // The first screenful arrives in sequence when the list opens; rows scrolled to later are simply there.
    val entrance = rememberPocketEntrance()
    LazyColumn(
        Modifier.weight(1f).fillMaxWidth().testTag("chats-home"), state = listState,
        contentPadding = PaddingValues(top = 2.dp, bottom = LocalHomeContentPadding.current.calculateBottomPadding() + 24.dp),
    ) {
        // While the connection is coming back by itself and the saved conversations are on screen, the header's mark is all that is said.
        val quietRestore = s.restoringConnection && s.directoryError == null && chats.isNotEmpty()
        if ((!s.online || showInitialLoading || s.directoryError != null) && !quietRestore) item(key = "home-state", contentType = "state") {
            HomeSyncState(s, onRetry = { onRefresh(search, archived, false) })
        }
        if (!archived && search.isBlank()) item(key = "project-tasks") {
            LocalTasks.current?.let { actions ->
                PRow("任务中心", { actions.show = true }, Modifier.padding(horizontal = 8.dp), icon = PocketIcons.Checklist)
            }
        }
        // With one agent's conversations shown, what it was asked without Pocket is a tap away.
        if (agent != null && agent != CodexAgent && onImport != null && !archived && search.isBlank()) item(key = "home-import") {
            PRow("导入 ${s.agentName(agent)} 的历史会话", { onImport(agent) }, Modifier.padding(horizontal = 8.dp).testTag("home-import"), icon = PocketIcons.Download)
        }
        if (attentionCount > 0 && !archived && search.isBlank()) item(key = "home-attention", contentType = "attention") {
            HomeAttentionEntry(attentionCount, onAttention, homeItemMotion(motion))
        }
        if (chats.isEmpty() && !s.directoryLoading && contentRows.isEmpty() && !contentLoading) item(key = "home-empty", contentType = "empty") {
            HomeEmptyState(search, project?.cwd, archived, s.online, canCreate,
                onClearFilters = { search = ""; onClearProject() }, onShowRecent = { archived = false }, onNew = onNew)
        }
        fun section(group: HomeChatGroup) {
            val expanded = homeGroupOpen(group, foldChoices)
            val shown = homeGroupShown(group, asked[group.id])
            val unread = group.chats.count { it.key.encoded in s.unreadKeys }
            item(key = "home-group-${group.id}", contentType = "group-header") {
                HomeGroupHeader(group, expanded, unread, {
                    foldChoices = homeGroupToggled(group, foldChoices)
                    // A section closed and opened again is its short self: it does not stay as long as it was made.
                    if (expanded) askedCounts = askedCounts.filterNot { it.substringAfter(':') == group.id }
                }, homeItemMotion(motion))
            }
            // Both project and status sections use the same lazy vertical flow.
            if (expanded) itemsIndexed(group.chats.subList(0, shown), key = { _, chat -> chat.key.encoded }, contentType = { _, _ -> "chat" }) { index, chat ->
                val archiveMethod = if (chat.archived) "thread/unarchive" else "thread/archive"
                ChatHomeRow(chat, statuses[chat.key.encoded].orEmpty(), chat.key.encoded in s.unreadKeys, s.online,
                    { onSelect(chat) }, { onPin(chat) }, { onArchive(chat) },
                    archiveEnabled = s.archiveUnavailableReason(chat) == null, showDivider = index < group.chats.lastIndex,
                    modifier = homeItemMotion(motion).pocketEntrance(entrance, index),
                    projectLabel = if (overview && group.subtitle == null) projectName(chat.cwd).takeIf(String::isNotBlank) else null,
                    agent = s.agentMark(chat), team = teams[chat.key])
            }
            if (expanded && group.initial in 1 until group.chats.size) item(key = "home-more-${group.id}", contentType = "group-more") {
                val set = { count: Int -> askedCounts = askedCounts.filterNot { it.substringAfter(':') == group.id } + "$count:${group.id}" }
                HomeGroupMore(group, shown, group.chats.subList(shown, group.chats.size).count { it.key.encoded in s.unreadKeys },
                    onMore = { set((shown + group.step).coerceAtMost(group.chats.size)) }, onLess = { set(group.initial) }, homeItemMotion(motion))
            }
        }
        // Projects left alone for a while wait behind one row: on a computer with dozens of them their headers alone filled pages.
        val older = groups.filter { it.folded }
        groups.forEach { if (!it.folded) section(it) }
        if (older.isNotEmpty()) {
            item(key = "home-older-projects", contentType = "group-header") {
                HomeOlderProjects(older.size, older.sumOf { group -> group.chats.count { it.key.encoded in s.unreadKeys } }, olderOpen,
                    { olderOpen = !olderOpen }, homeItemMotion(motion))
            }
            if (olderOpen) older.forEach { section(it) }
        }
        if (s.nextThreads != null && s.online) item(key = "home-load-more", contentType = "footer") {
            Box(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 16.dp), contentAlignment = Alignment.Center) {
                PocketButton(stringResource(R.string.load_more), { onRefresh(search, archived, true) }, secondary = true, enabled = !s.directoryRefreshing)
            }
        }
        // Under the conversations whose titles match: those in which something said does.
        if (content != null && contentShown && (contentRows.isNotEmpty() || contentLoading || content.state.more)) {
            item(key = "home-group-content", contentType = "group-header") {
                HomeContentHeader(contentRows.size, contentLoading, homeItemMotion(motion))
            }
            items(contentRows, key = { "content:" + it.key.encoded }, contentType = { "content" }) { match ->
                ContentHomeRow(match, { hit -> keyboard?.hide(); content.open(match, hit) }, homeItemMotion(motion))
            }
            if (content.state.more) item(key = "home-content-more", contentType = "group-more") {
                HomeContentMore(content.state.truncated, contentLoading, content.more, homeItemMotion(motion))
            }
        }
    }
}

/** Rows that come, go or move within the list. Nothing is attached when motion is off, so items change at once. */
private fun LazyItemScope.homeItemMotion(motion: Boolean): Modifier =
    if (motion) Modifier.animateItem(PocketMotion.enter(), PocketMotion.state(), PocketMotion.exit()) else Modifier

@Composable
private fun HomeSyncState(s: PocketState, onRetry: () -> Unit) {
    val locationKind = LocalExecutionLocation.current?.kind
    val restoring = s.restoringConnection && s.directoryError == null
    Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp).testTag("home-sync-state"),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        if (restoring || (s.online && s.directoryLoading && s.directoryError == null)) PocketLoader()
        else PIcon(if (s.directoryError != null) PocketIcons.ErrorOutline else PocketIcons.Computer, null, Modifier.size(18.dp),
            tint = if (s.directoryError != null) Pocket.colors.danger else Pocket.colors.inkMuted)
        PText(when {
            s.directoryError != null -> s.directoryError
            restoring -> "正在恢复连接 · 已保留本机记录"
            !s.online -> when (locationKind) {
                ExecutionTargetKind.ThisPhone -> if (LocalThisPhoneSetup.current != null) "此手机还没有装好运行环境，装好后就能在这里运行 Codex"
                    else "此手机的 Codex 未连接，显示已缓存的会话"
                ExecutionTargetKind.LinuxSsh -> "SSH 主机离线，显示已缓存的会话"
                ExecutionTargetKind.Computer, null -> stringResource(R.string.v03_home_cached)
            }
            else -> "正在读取会话列表…"
        },
            Modifier.weight(1f), style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted)
        if (s.online && s.directoryError != null) PocketTextButton(onRetry, enabled = !s.directoryRefreshing) { PText(stringResource(R.string.v03_home_retry)) }
        else if (!s.online && !restoring && s.directoryError == null) LocalThisPhoneSetup.current?.let { setup ->
            PocketTextButton(setup, Modifier.testTag("home-this-phone-setup")) { PText("去安装") }
        }
    }
}
@Composable
internal fun HomeScopeTab(text: String, selected: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier, toward: Float = .5f) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val focused by interaction.collectIsFocusedAsState()
    // [toward] is the side the other tab is on (0 start, 1 end): the underline leaves toward it and arrives from it,
    // so one line is seen to pass between the two.
    val indicator by animateFloatAsState(if (selected) 1f else 0f, PocketMotion.state<Float>().orSnap(rememberPocketMotion()), label = "home-scope-selection")
    Box(
        modifier.heightIn(min = 48.dp).widthIn(min = 64.dp).clip(RoundedCornerShape(8.dp))
            .background(if (pressed || focused) Pocket.colors.sunken else Color.Transparent)
            .selectable(selected, interactionSource = interaction, indication = null, role = Role.Tab, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        PocketTabLabel(text, selected, Modifier.padding(horizontal = 2.dp, vertical = 12.dp),
            style = Pocket.type.label,
            color = if (selected) Pocket.colors.ink else Pocket.colors.inkMuted)
        Box(Modifier.align(Alignment.BottomCenter).width(26.dp).height(2.dp).graphicsLayer {
            alpha = indicator.coerceIn(0f, 1f); scaleX = indicator.coerceAtLeast(0f)
            transformOrigin = androidx.compose.ui.graphics.TransformOrigin(toward, .5f)
        }.background(Pocket.colors.ink, CircleShape))
    }
}

@Composable
private fun HomeGroupHeader(group: HomeChatGroup, expanded: Boolean, unread: Int, onToggle: () -> Unit, modifier: Modifier = Modifier) {
    val rotation by animateFloatAsState(if (expanded) 90f else 0f, PocketMotion.glyph<Float>().orSnap(rememberPocketMotion()), label = "home-group-${group.id}")
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val c = Pocket.colors
    val tint by animateColorAsState(if (pressed) c.ink else c.inkMuted, tween(pocketMotionMillis(120)), label = "home-group-tint")
    // A section label like the Codex sidebar: folder, project name, count. The full path stays in accessibility only.
    Row(modifier.padding(horizontal = 10.dp).fillMaxWidth().heightIn(min = 44.dp).padding(top = 6.dp)
        .clickable(interactionSource = interaction, indication = null, role = Role.Button, onClick = onToggle)
        .testTag("home-group-${group.id}")
        .semantics { heading(); stateDescription = tr(if (expanded) "已展开，${group.chats.size} 个会话" else "已收起，${group.chats.size} 个会话")
            group.subtitle?.let { contentDescription = group.title + dev.codexpocket.app.trMark("，") + it } }
        .padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        // A project is a folder; the sections taken out of the projects carry the mark their rows carry.
        when {
            group.subtitle != null -> PIcon(PocketIcons.Folder, null, Modifier.size(15.dp), tint = tint)
            group.id == "attention" -> PIcon(PocketIcons.PendingActions, null, Modifier.size(15.dp), tint = c.accent)
            group.id == "running" -> PSpinner(Modifier.size(13.dp), stroke = 1.6.dp, color = tint)
            group.id == "pinned" -> PIcon(PocketIcons.PushPin, null, Modifier.size(15.dp), tint = tint)
        }
        Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            PText(group.title, Modifier.weight(1f, fill = false), style = Pocket.type.label, fontWeight = FontWeight.SemiBold, color = tint, translate = group.subtitle == null,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
            PText(group.chats.size.toString(), color = c.inkMuted.copy(alpha = .7f), style = Pocket.type.labelSmall)
        }
        // Closed, a section still says whether anything in it is new and when it was last worked in.
        HomeClosedNote(!expanded) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (unread > 0) Box(Modifier.size(6.dp).background(c.accent, CircleShape).testTag("home-group-unread-${group.id}"))
                homeRelativeTime(group.latest, System.currentTimeMillis())?.let {
                    PText(it, style = Pocket.type.labelSmall, color = c.inkMuted.copy(alpha = .7f), maxLines = 1)
                }
            }
        }
        PIcon(PocketIcons.ChevronRight, null, Modifier.size(14.dp).rotate(rotation), tint = tint)
    }
}

/** The one row the projects nothing has happened in wait behind. */
@Composable
private fun HomeOlderProjects(count: Int, unread: Int, open: Boolean, onToggle: () -> Unit, modifier: Modifier = Modifier) {
    val rotation by animateFloatAsState(if (open) 90f else 0f, PocketMotion.glyph<Float>().orSnap(rememberPocketMotion()), label = "home-older")
    val c = Pocket.colors
    Row(modifier.padding(horizontal = 10.dp).fillMaxWidth().heightIn(min = 48.dp).padding(top = 6.dp).clip(RoundedCornerShape(14.dp))
        .clickable(role = Role.Button, onClick = onToggle).testTag("home-older-projects")
        .semantics { heading(); stateDescription = tr(if (open) "已展开，$count 个项目" else "已收起，$count 个项目") }
        .padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        PIcon(PocketIcons.Inventory2, null, Modifier.size(15.dp), tint = c.inkMuted)
        PText("更早的项目", style = Pocket.type.label, fontWeight = FontWeight.SemiBold, color = c.inkMuted, maxLines = 1)
        PText(count.toString(), Modifier.weight(1f), color = c.inkMuted.copy(alpha = .7f), style = Pocket.type.labelSmall)
        if (unread > 0 && !open) {
            Box(Modifier.size(6.dp).background(c.accent, CircleShape))
            PText("$unread 条未读", style = Pocket.type.labelSmall, color = c.accent, maxLines = 1)
        }
        PIcon(PocketIcons.ChevronRight, null, Modifier.size(14.dp).rotate(rotation), tint = c.inkMuted)
    }
}

/** What a closed section says beside its arrow fades in and out with it; it takes no room while the section is open. */
@Composable
private fun HomeClosedNote(visible: Boolean, content: @Composable () -> Unit) {
    val shown by animateFloatAsState(if (visible) 1f else 0f, PocketMotion.state<Float>().orSnap(rememberPocketMotion()), label = "home-group-closed")
    if (shown > 0f) Box(Modifier.graphicsLayer { alpha = shown.coerceIn(0f, 1f) }) { content() }
}

/**
 * The foot of a section that is longer than what it shows: how many more there are (and how many of those are new),
 * and, once it has been made longer, the way back to its short self.
 */
@Composable
private fun HomeGroupMore(group: HomeChatGroup, shown: Int, unreadBelow: Int, onMore: () -> Unit, onLess: () -> Unit, modifier: Modifier = Modifier) {
    val c = Pocket.colors
    val left = group.chats.size - shown
    val title = if (group.subtitle == null) tr(group.title) else group.title
    val more = androidx.compose.ui.res.pluralStringResource(R.plurals.home_more_in_group, left, title, left)
    val collapse = stringResource(R.string.home_collapse_group, title)
    Row(modifier.fillMaxWidth().padding(start = 10.dp, end = 10.dp, bottom = 2.dp).testTag("home-more-${group.id}"),
        verticalAlignment = Alignment.CenterVertically) {
        if (left > 0) PTextAction(onMore, Modifier.testTag("home-more-show-${group.id}")
            .semantics { contentDescription = more }, tint = c.inkMuted) {
            PIcon(PocketIcons.ExpandMore, null, Modifier.padding(end = 6.dp).size(15.dp))
            PText("显示更多", maxLines = 1)
            PSwapText(" · 还有 $left 条", style = Pocket.type.labelSmall, color = c.inkMuted.copy(alpha = .7f))
            if (unreadBelow > 0) {
                Box(Modifier.padding(start = 8.dp, end = 4.dp).size(6.dp).background(c.accent, CircleShape))
                PText("$unreadBelow 条未读", style = Pocket.type.labelSmall, color = c.accent, maxLines = 1)
            }
        }
        Spacer(Modifier.weight(1f))
        if (shown > group.initial) PTextAction(onLess, Modifier.testTag("home-more-less-${group.id}")
            .semantics { contentDescription = collapse }, tint = c.inkMuted) {
            PIcon(PocketIcons.ExpandLess, null, Modifier.padding(end = 6.dp).size(15.dp))
            PText("收起", maxLines = 1)
        }
    }
}

/** "刚刚", "5 分钟前", "14:32", "昨天", "11/3": short enough to share the title line. */
internal fun homeRelativeTime(millis: Long, now: Long): String? {
    if (millis <= 0) return null
    val diff = now - millis
    if (diff < 0) return null
    val minutes = diff / 60_000
    val zone = java.util.TimeZone.getDefault()
    val day = { t: Long -> (t + zone.getOffset(t)) / 86_400_000 }
    val days = day(now) - day(millis)
    val calendar = java.util.Calendar.getInstance().apply { timeInMillis = millis }
    return when {
        minutes < 1 -> "刚刚"
        minutes < 60 -> "$minutes 分钟前"
        days == 0L -> "%02d:%02d".format(calendar.get(java.util.Calendar.HOUR_OF_DAY), calendar.get(java.util.Calendar.MINUTE))
        days == 1L -> "昨天"
        days < 7 -> "$days 天前"
        java.util.Calendar.getInstance().apply { timeInMillis = now }.get(java.util.Calendar.YEAR) == calendar.get(java.util.Calendar.YEAR) ->
            "${calendar.get(java.util.Calendar.MONTH) + 1}/${calendar.get(java.util.Calendar.DAY_OF_MONTH)}"
        else -> "${calendar.get(java.util.Calendar.YEAR)}/${calendar.get(java.util.Calendar.MONTH) + 1}/${calendar.get(java.util.Calendar.DAY_OF_MONTH)}"
    }
}

@Composable
private fun HomeAttentionEntry(count: Int, onClick: () -> Unit, modifier: Modifier = Modifier) {
    PocketTextButton(
        onClick = onClick,
        modifier = modifier.padding(horizontal = 20.dp, vertical = 8.dp).fillMaxWidth().testTag("home-attention")
            .border(.7.dp, Pocket.colors.line.copy(alpha = .55f), RoundedCornerShape(14.dp)),
        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 12.dp),
    ) {
        PIcon(PocketIcons.PendingActions, null, Modifier.size(19.dp), tint = Pocket.colors.accent)
        PText("需要你确认", Modifier.weight(1f).padding(horizontal = 10.dp), style = Pocket.type.body)
        PText(count.toString(), style = Pocket.type.label, color = Pocket.colors.inkMuted)
        PIcon(PocketIcons.ChevronRight, null, Modifier.padding(start = 8.dp).size(16.dp), tint = Pocket.colors.inkMuted)
    }
}

@Composable
private fun HomeProjectsSheet(projects: List<HomeProject>, selected: HomeProject?, onDismiss: () -> Unit, onSelect: (HomeProject?) -> Unit) {
    var query by rememberSaveable { mutableStateOf("") }
    val matches = remember(projects, query) { projects.filter { it.cwd.contains(query.trim(), ignoreCase = true) || it.title.contains(query.trim(), ignoreCase = true) } }
    PocketSheet(title = stringResource(R.string.projects), onDismiss = onDismiss, subtitle = "选择这台电脑上的项目") {
        Box(Modifier.padding(horizontal = 16.dp)) { PocketSearch(query, { query = it }, "搜索项目名称或路径") }
        Spacer(Modifier.height(8.dp))
        PocketActionRow(
            title = stringResource(R.string.all_projects),
            icon = PocketIcons.FolderOpen,
            onClick = { onSelect(null) },
            selected = selected == null,
        )
        PocketSectionLabel(if (query.isBlank()) "项目目录" else "搜索结果")
        LazyColumn(Modifier.fillMaxWidth().heightIn(max = 360.dp).testTag("home-projects-list"), contentPadding = PaddingValues(horizontal = 10.dp, vertical = 8.dp)) {
            items(matches, key = { it.id }) { project ->
                PocketActionRow(
                    title = project.title,
                    subtitle = project.cwd,
                    translate = project.cwd.isBlank(),
                    icon = PocketIcons.FolderOpen,
                    onClick = { onSelect(project) },
                    selected = selected == project,
                )
            }
            if (matches.isEmpty()) item {
                PText(
                    if (query.isBlank()) "已同步对话的项目会显示在这里" else stringResource(R.string.v02_no_results),
                    Modifier.padding(horizontal = 16.dp, vertical = 24.dp),
                    style = Pocket.type.body,
                    color = Pocket.colors.inkMuted,
                )
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun ChatHomeRow(
    chat: ChatEntity,
    status: String,
    unread: Boolean,
    online: Boolean,
    onSelect: () -> Unit,
    onPin: () -> Unit,
    onArchive: () -> Unit,
    archiveEnabled: Boolean = online,
    showDivider: Boolean = true,
    modifier: Modifier = Modifier,
    projectLabel: String? = null,
    // Whose conversation it is, where it is not Codex's: the other agent's name as the computer gives it.
    agent: String? = null,
    // The team in it, where it has one: who is in it is seen from the list, and whether any of them is at work.
    team: TeamRoom? = null,
) {
    val context = LocalContext.current
    var menu by rememberSaveable(chat.key.encoded) { mutableStateOf(false) }
    val title = chat.title.shownTitle().ifBlank { stringResource(R.string.untitled_chat) }
    val actionsLabel = stringResource(R.string.chat_actions_named, title)
    val unreadLabel = stringResource(R.string.v02_unread)
    val rowStatus = if (status == "lastRunning") "上次运行中" else context.stateLabel(status.ifBlank { "idle" })
    val preview = remember(chat.preview) { homeSafePreview(chat.preview) }
    val configuration = LocalConfiguration.current
    val timestamp = remember(chat.updatedAt, configuration.locales.toLanguageTags()) {
        homeUpdatedAtMillis(chat.updatedAt).takeIf { it > 0 }?.let {
            DateFormat.getDateTimeInstance(DateFormat.SHORT, DateFormat.SHORT).format(Date(it))
        }.orEmpty()
    }
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val focused by interaction.collectIsFocusedAsState()
    // Touch feedback belongs to the held row and ends with the press, without a trailing gray flash.
    val keyboardFocused = focused && LocalInputModeManager.current.inputMode == InputMode.Keyboard
    val pressColor = if (pressed || keyboardFocused) Pocket.colors.sunken else Color.Transparent
    val scale by animateFloatAsState(if (pressed) .985f else 1f, pocketPressSpring(), label = "home-row-scale")
    val relative = remember(chat.updatedAt, timestamp) { homeRelativeTime(homeUpdatedAtMillis(chat.updatedAt), System.currentTimeMillis()) ?: timestamp }
    val c = Pocket.colors
    // Two quiet lines: title + time, then a one-line preview. State shows only when it needs attention;
    // actions are a long press away (also exposed to accessibility as the long-click action).
    Column(modifier.fillMaxWidth().padding(horizontal = 10.dp)) {
        Column(Modifier.fillMaxWidth().heightIn(min = 64.dp).pocketMorphSource("chat:${chat.key.encoded}").graphicsLayer { scaleX = scale; scaleY = scale }
            .clip(RoundedCornerShape(16.dp)).background(pressColor)
            .combinedClickable(interactionSource = interaction, indication = null, onClick = onSelect, onLongClick = { menu = true },
                onLongClickLabel = tr(actionsLabel), role = Role.Button)
            .semantics { stateDescription = tr(listOfNotNull(unreadLabel.takeIf { unread }, rowStatus).joinToString("，")) }
            .testTag("home-chat-${chat.key.encoded}").padding(horizontal = 12.dp, vertical = 10.dp), verticalArrangement = Arrangement.Center) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                // An agent's own mark is at work while its conversation is, and says so in the spinner's stead.
                HomeRowStatus(status, unread, chat.pinned, marked = agent != null && agentHasMark(chat.agent))
                // Another agent's runtime says "cli" too, and its conversation is not Codex CLI's: it carries its agent's mark instead.
                if (agent != null) PAgentTag(chat.agent, agent, Modifier.testTag("home-agent-${chat.key.encoded}"), working = status == "inProgress")
                else if (chat.source == "cli") PIcon(PocketIcons.CliOrigin, "CLI 会话",
                    Modifier.size(14.dp).testTag("home-cli-${chat.key.encoded}"),
                    tint = c.inkMuted.copy(alpha = .65f))
                PText(title, Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis,
                    style = Pocket.type.body, fontWeight = if (unread) FontWeight.SemiBold else FontWeight.Medium, translate = false)
                LocalStashChatTags.current[chat.key.encoded]?.let { ids ->
                    PText(ids.joinToString(" ") { "#$it" }, Modifier.testTag("home-stash-${chat.key.encoded}"), maxLines = 1,
                        style = Pocket.type.labelSmall, color = c.accent)
                }
                if (team != null) TeamHomeMark(team, Modifier.testTag("home-team-${chat.key.encoded}"))
                // Begun in the agent's own command line and brought in: it may go on there as well.
                if (chat.imported) PBadge("导入", Modifier.testTag("home-imported-${chat.key.encoded}"), dense = true)
                if (relative.isNotBlank()) PText(relative, maxLines = 1, style = Pocket.type.labelSmall, color = c.inkMuted)
            }
            // The state is the app's word and is said in the language shown; what follows it is the conversation's own.
            // Members at work while the conversation itself rests are said where its own state would be.
            val members = team?.let(::teamHomeState)
            val said = when (status) {
                "failed", "pending", "inProgress", "lastRunning" -> tr(rowStatus) + if (preview.isNotBlank()) " · $preview" else ""
                else -> if (members != null) tr(members) + (if (preview.isNotBlank()) " · $preview" else "") else preview
            }
            // Out of its project's section, a conversation leads its line with the project it is from.
            val line = if (projectLabel == null) said else projectLabel + if (said.isNotBlank()) " · $said" else ""
            if (line.isNotBlank()) PText(line, Modifier.padding(top = 3.dp), maxLines = 1, overflow = TextOverflow.Ellipsis,
                style = Pocket.type.body, color = if (status == "failed") c.danger else c.inkMuted, translate = false)
        }
    }
    if (menu) {
        PocketSheet(title = title, onDismiss = { menu = false }, subtitle = chat.cwd.takeIf(String::isNotBlank)) {
            PocketSectionLabel(stringResource(R.string.chat_actions))
            PocketActionRow(
                title = stringResource(if (chat.pinned) R.string.unpin else R.string.pin),
                icon = PocketIcons.PushPin,
                subtitle = if (chat.pinned) "恢复到最近聊天排序" else "在这台手机上优先显示",
                onClick = { menu = false; onPin() },
            )
            PocketActionRow(
                title = stringResource(if (chat.archived) R.string.unarchive else R.string.archive),
                icon = PocketIcons.Inventory2,
                enabled = online && archiveEnabled,
                subtitle = when {
                    !online -> stringResource(R.string.offline_error)
                    !archiveEnabled -> stringResource(R.string.v02_unavailable)
                    chat.archived -> "移回最近聊天，保留对话内容"
                    else -> "移到已归档，对话内容仍会保留"
                },
                onClick = { if (online && archiveEnabled) { menu = false; onArchive() } },
            )
        }
    }
}

@Composable
private fun HomeRowStatus(status: String, unread: Boolean, pinned: Boolean, marked: Boolean = false) {
    val icon = when (status) {
        "inProgress", "lastRunning" -> PocketIcons.PlayCircle
        "pending" -> PocketIcons.PendingActions
        "unknown" -> PocketIcons.Info
        "failed" -> PocketIcons.ErrorOutline
        "offline" -> PocketIcons.Computer
        else -> if (pinned) PocketIcons.PushPin else null
    }
    // Leading marker only when there is something to say; idle/stopped rows carry no badge.
    val shown = icon.takeIf { status in setOf("inProgress", "lastRunning", "pending", "failed") || (pinned && status !in setOf("unknown", "offline")) }
    val spared = marked && status == "inProgress"
    if (!unread && (shown == null || spared)) return
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        if (unread) Box(Modifier.size(7.dp).background(Pocket.colors.accent, CircleShape).testTag("unread"))
        if (spared) Unit
        else if (status == "inProgress") PSpinner(Modifier.size(13.dp).testTag("home-running"), stroke = 1.6.dp, color = Pocket.colors.ink)
        else if (shown != null) PIcon(
            shown, null, Modifier.size(15.dp),
            tint = when (status) {
                "pending" -> Pocket.colors.accent
                "failed" -> Pocket.colors.danger
                "inProgress" -> Pocket.colors.ink
                else -> Pocket.colors.inkMuted
            },
        )
    }
}

internal fun projectName(path: String): String = path.trimEnd('\\', '/').substringAfterLast('\\').substringAfterLast('/').ifBlank { path }

@Composable
internal fun HomeIconAction(icon: ImageVector, label: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val focused by interaction.collectIsFocusedAsState()
    val pressColor by animateColorAsState(if (pressed || focused) Pocket.colors.fillStrong else Color.Transparent, tween(pocketMotionMillis(120)), label = "home-icon-press")
    val iconScale by animateFloatAsState(if (pressed) .88f else 1f, pocketPressSpring(), label = "home-icon-scale")
    val taps = rememberPTaps()
    Box(
        modifier.size(48.dp).clip(CircleShape).background(pressColor)
            .clickable(interactionSource = interaction, indication = null, role = Role.Button, onClick = taps.then(onClick))
            .semantics { contentDescription = tr(label) },
        contentAlignment = Alignment.Center,
    ) { PTapIcon(icon, taps.count, Modifier.size(20.dp).graphicsLayer { scaleX = iconScale; scaleY = iconScale }, tint = Pocket.colors.inkMuted) }
}

@Composable
private fun HomeEmptyState(search: String, project: String?, archived: Boolean, online: Boolean, canCreate: Boolean, onClearFilters: () -> Unit, onShowRecent: () -> Unit, onNew: () -> Unit) {
    val filtered = search.isNotBlank() || project != null
    Column(Modifier.fillMaxWidth().padding(horizontal = 28.dp, vertical = 40.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(Modifier.size(52.dp).background(Pocket.colors.sunken, RoundedCornerShape(18.dp)), contentAlignment = Alignment.Center) {
            PIcon(if (filtered) PocketIcons.Search else if (archived) PocketIcons.Inventory2 else PocketIcons.ChatBubbleOutline, null, Modifier.size(24.dp), tint = Pocket.colors.inkMuted)
        }
        PText(
            if (filtered) stringResource(R.string.no_matches) else if (archived) "还没有归档的聊天" else stringResource(R.string.no_chats),
            style = Pocket.type.title,
            textAlign = TextAlign.Center,
        )
        PText(
            when {
                filtered -> "试试其他关键词，或清除项目筛选。"
                !online -> stringResource(R.string.no_cache)
                archived -> "归档后的对话会保留在这里，随时可以移回。"
                else -> "从一个问题开始，或继续电脑上的工作。"
            },
            style = Pocket.type.body,
            color = Pocket.colors.inkMuted,
            textAlign = TextAlign.Center,
        )
        when {
            filtered -> PocketButton("清除筛选", onClearFilters, secondary = true)
            archived -> PocketButton(stringResource(R.string.v02_recent), onShowRecent, secondary = true)
            canCreate -> PocketButton(stringResource(R.string.new_chat), onNew)
        }
    }
}

@Composable
internal fun PocketSearch(value: String, onValue: (String) -> Unit, hint: String) {
    val focus = LocalFocusManager.current
    val interaction = remember { MutableInteractionSource() }
    val focused by interaction.collectIsFocusedAsState()
    val borderColor by animateColorAsState(if (focused) Pocket.colors.inkFaint.copy(alpha = .6f) else Pocket.colors.line.copy(alpha = .25f), tween(pocketMotionMillis(160)), label = "home-search-focus")
    PSurface(shape = RoundedCornerShape(14.dp), color = Pocket.colors.sunken.copy(alpha = .45f), border = BorderStroke(.7.dp, borderColor), modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.heightIn(min = 48.dp).padding(start = 14.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            PIcon(PocketIcons.Search, null, Modifier.size(20.dp), tint = Pocket.colors.inkMuted)
            BasicTextField(
                value, onValue,
                Modifier.weight(1f).padding(vertical = 12.dp).semantics { contentDescription = tr(hint) },
                singleLine = true,
                textStyle = Pocket.type.body.copy(color = Pocket.colors.ink),
                cursorBrush = SolidColor(Pocket.colors.solid),
                interactionSource = interaction,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { focus.clearFocus() }),
                decorationBox = { inner ->
                    Box { if (value.isEmpty()) PText(hint, color = Pocket.colors.inkMuted, style = Pocket.type.body); inner() }
                },
            )
            if (value.isNotEmpty()) HomeIconAction(PocketIcons.Close, "清空搜索", { onValue("") }) else Spacer(Modifier.width(10.dp))
        }
    }
}

@Composable
internal fun EmptyState(title: String, detail: String) {
    Column(Modifier.fillMaxWidth().padding(vertical = 40.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        PText(title, style = Pocket.type.titleLarge)
        PText(detail, style = Pocket.type.body, color = Pocket.colors.inkMuted)
    }
}

@Composable
internal fun DeviceOverview(s: PocketState, onInspect: () -> Unit, onSettings: () -> Unit, onReconnect: () -> Unit, onPair: (() -> Unit)? = null) {
    val context = LocalContext.current
    val locationKind = LocalExecutionLocation.current?.kind
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(LocalHomeContentPadding.current).padding(22.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            PIcon(PocketIcons.Computer, null, Modifier.size(32.dp))
            Column { PText(s.computerName, style = Pocket.type.titleLarge); PText(context.stateLabel(s.connectionPhase.ifBlank { s.connection }), color = Pocket.colors.inkMuted) }
        }
        if (s.connectionDetail.isNotBlank()) PText(s.connectionDetail, style = Pocket.type.body)
        if (s.lastSyncAt > 0) PText(stringResource(R.string.v02_sync, DateFormat.getTimeInstance(DateFormat.SHORT).format(Date(s.lastSyncAt))), style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted)
        PDivider()
        s.runtimes.forEach { runtime ->
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Box(Modifier.size(7.dp).background(if (runtime.online) Pocket.colors.accent else Pocket.colors.inkFaint, CircleShape))
                Column(Modifier.weight(1f)) { PText(context.runtimeLabel(runtime, locationKind)); PText(runtimeVersionLabel(runtime.version), style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted) }
                PText(context.stateLabel(if (runtime.online) "online" else "offline"), style = Pocket.type.labelSmall)
            }
        }
        if (s.runtimes.isEmpty()) PText(stringResource(R.string.v02_no_runtime), color = Pocket.colors.inkMuted)
        if(s.connectionPhase == "authorization_required" && onPair != null) {
            PocketButton("重新扫码配对", onPair, modifier = Modifier.fillMaxWidth().testTag("repair-pairing"))
            PText("在电脑上生成新的配对码。当前会话缓存和草稿会保留。", style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted)
        } else Row { PocketTextButton(onClick = onInspect, enabled = s.online) { PText(stringResource(R.string.v02_inspect)) }; PocketTextButton(onClick = onReconnect) { PText(stringResource(R.string.reconnect)) } }
        PDivider()
        PocketTextButton(onClick = onSettings) { PIcon(PocketIcons.Tune, null); Spacer(Modifier.width(8.dp)); PText(stringResource(R.string.settings)) }
    }
}
