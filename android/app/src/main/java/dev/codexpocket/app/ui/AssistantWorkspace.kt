package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.focusTarget
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/** Names used by pages written at different times, folded onto the pages that exist. */
internal fun assistantDestination(destination: String) = when (destination) {
    "Schedules" -> "Plans"; "Results" -> "Artifacts"; "Pending" -> "Tasks"; "Chat" -> "Main"; else -> destination
}
internal fun assistantPageTitle(page: String) = when {
    page == "Main" -> "口袋助理"; page == "Tasks" -> "工作对话"; page == "Artifacts" -> "文件"; page == "Plans" -> "计划"
    page == "Memory" -> "记忆"; page == "Settings" -> "助理设置"; page.startsWith("Task:") -> "工作对话"; page.startsWith("Artifact:") -> "文件"
    page.startsWith("Group:") -> "工作分工"; page.startsWith("Result:") -> "完整结果"; page.startsWith("Delivery:") -> "文件"; else -> "计划"
}

/**
 * One stage: the conversation with the assistant, under a glass bar and above a glass dock. Tasks, results, plans,
 * memory and settings are pages pushed over it; Back returns one level at a time and the stage comes back as it was
 * left. Native execution and request identities continue through the existing repository and service.
 */
@Composable internal fun AssistantWorkspace(state: AssistantUiState, models: List<NativeModel>, runtimes: List<AssistantRuntimeChoice>,
    workspaces: List<AssistantWorkspaceChoice>, onAction: (AssistantAction) -> Unit, onOpenThread: (String, String) -> Unit, onBack: () -> Unit,
    modifier: Modifier, nowMs: Long, connected: Boolean, onProjectSelected: (AssistantWorkspaceChoice?) -> Unit) {
    ProvideMarkdownRendering {
        val snapshot = state.snapshot
        val owner = state.computerId
        var page by rememberSaveable(owner) { mutableStateOf("Main") }
        var stack by rememberSaveable(owner) { mutableStateOf(emptyList<String>()) }
        var error by remember { mutableStateOf<String?>(null) }
        val holder = rememberSaveableStateHolder()
        val canAct = connected && snapshot?.enabled == true && snapshot.fresh != false && state.readError == null && !state.loading
        fun act(make: () -> AssistantAction) { runCatching(make).onSuccess { error = null; onAction(it) }.onFailure { error = it.message } }
        fun navigate(destination: String) {
            val next = assistantDestination(destination)
            // A delegated job already has a conversation. Open it directly instead of
            // making the reader pass through a second task dashboard.
            if (next.startsWith("Task:")) {
                val task = snapshot?.tasks?.firstOrNull { it.id == next.substringAfter(':') }
                val thread = task?.let { state.jobView(it).threadId }
                if (thread != null && !snapshot?.runtimeId.isNullOrBlank()) {
                    onOpenThread(snapshot!!.runtimeId!!, thread)
                    return
                }
            }
            if (next != page) { stack = stack + page; page = next }
        }
        fun back() {
            if (stack.isNotEmpty()) { page = stack.last(); stack = stack.dropLast(1) }
            else if (page != "Main") page = "Main" else onBack()
        }
        // How deep each page sits, kept for a page that has just been left so the stage knows which way it goes.
        val depths = remember(owner) { HashMap<String, Int>() }
        depths[page] = if (page == "Main") 0 else stack.size.coerceAtLeast(1)
        val mainVisible = page == "Main"
        val previous = stack.lastOrNull() ?: "Main".takeIf { page != "Main" }
        // A command whose outcome is unsettled is named for as long as it is, whatever a later refresh reports.
        // The page reads again every two seconds, so one read that fails, a connection that is coming back and a snapshot
        // that is a moment old put themselves right. Only a read that keeps failing is said, and only as itself.
        val readIssue = state.readError?.takeUnless(::assistantPassing)
        val readIssueStays = rememberLingering(readIssue != null, AssistantCalm.ArrivingMillis)
        val issue = error ?: readIssue?.takeIf { readIssueStays } ?: state.unconfirmedFeedback?.takeUnless { snapshot?.protocolVersion == 2 } ?: state.error?.takeUnless {
            assistantPassing(it) || (it == state.unconfirmedFeedback && snapshot?.protocolVersion == 2) ||
                (page == "Main" && snapshot?.prepared != true && it in listOf(snapshot?.preparationIssue, state.preparationFailure))
        }
        val loadingStays = rememberLingering(state.loading, AssistantCalm.GreetingMillis)
        val notice: @Composable () -> Unit = {
            AssistantStatusRow(issue, issue != null && issue == state.unconfirmedFeedback, loadingStays) { act { AssistantActions.read(snapshot?.after ?: 0) } }
        }
        // The overlay layer hands focus back to the page when a menu, sheet or dialog closes. Taking it here keeps it
        // from landing on the first text field, which would raise the keyboard on a page that was only opened.
        Box(modifier.fillMaxSize().background(Pocket.colors.bg).testTag("assistant-workspace").focusTarget()) {
            // On the first page there is nothing here to go back to: whoever opened the assistant previews the way out.
            PStage(page, depth = { depths[it] ?: 1 }, back = previous, onBack = ::back, source = { it.takeIf { name -> ':' in name } }) { page ->
                holder.SaveableStateProvider("$owner:$page") {
                    if (page == "Main") AssistantStage(state, workspaces, canAct, connected, ::act, ::navigate, onOpenThread, ::back, onProjectSelected, notice, models, mainVisible, nowMs)
                    else AssistantSubpage(assistantPageTitle(page), ::back, notice) {
                        when {
                            page == "Tasks" -> AssistantTasksPage(state, ::navigate, canAct, ::act)
                            page == "Artifacts" -> AssistantDeliveryPage(null, state, canAct, ::act, ::navigate, onOpenThread)
                            page == "Plans" -> AssistantSchedules(state, workspaces, canAct, nowMs, onProjectSelected, ::navigate, ::act)
                            page == "Settings" -> AssistantSettingsPage(state, models, runtimes, canAct, ::act, connected)
                            page == "Memory" -> AssistantMemoryPage(state, canAct, ::act)
                            page.startsWith("Task:") -> AssistantWorkDetail(page.substringAfter(':'), state, canAct, ::act, ::navigate, onOpenThread)
                            page.startsWith("Delivery:") -> AssistantDeliveryPage(page.substringAfter(':'), state, canAct, ::act, ::navigate, onOpenThread)
                            page.startsWith("ScheduleFrom:") -> {
                                val task = snapshot?.tasks?.firstOrNull { it.id == page.substringAfter(':') }
                                AssistantScheduleForm(snapshot?.runtimeId.orEmpty(), state, workspaces, nowMs, canAct, ::back, onProjectSelected, ::act, initialPrompt = task?.prompt.orEmpty())
                            }
                            else -> AssistantDetailPage(page, state, canAct, ::act, onOpenThread, workspaces, ::navigate)
                        }
                    }
                }
            }
        }
    }
}

/**
 * Where glass cannot refract what is under it (older systems, power saving, high contrast), the chrome stands on a
 * veil of the page colour, so the conversation fades out before it instead of showing between its parts.
 */
@Composable
private fun Modifier.assistantChromeVeil(top: Boolean): Modifier {
    val preferences = rememberPocketGlassPreferences()
    val optics = LocalPocketGlass.current && !preferences.highContrast && !preferences.batterySaver && LocalView.current.isHardwareAccelerated &&
        android.os.Build.VERSION.SDK_INT >= 31
    if (optics) return this
    val page = Pocket.colors.bg
    return background(if (top) Brush.verticalGradient(0f to page, .86f to page, 1f to page.copy(alpha = 0f))
        else Brush.verticalGradient(0f to page.copy(alpha = 0f), .22f to page, 1f to page))
}

/**
 * The bar every assistant page shares: back, the title in a glass capsule, then actions. On the conversation the
 * capsule is the assistant itself ([identity]) and opens what there is to know about it ([onTitle]).
 */
@Composable
private fun AssistantTopBar(title: String, onBack: () -> Unit, onTitle: (() -> Unit)? = null, identity: (@Composable RowScope.() -> Unit)? = null,
    actions: @Composable RowScope.() -> Unit = {}) {
    Row(Modifier.fillMaxWidth().statusBarsPadding().padding(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 6.dp).testTag("assistant-top-bar"),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        PGlassIconButton(PocketIcons.ArrowBack, "返回", onBack, Modifier.testTag("assistant-back"))
        // The capsule is one control when it opens something: its tag is on the node that takes the tap.
        PocketGlassSurface(Modifier.weight(1f).testTag(if (onTitle != null) "assistant-title-menu" else "assistant-header-glass"), PocketRadii.capsule, onClick = onTitle) {
            Row(Modifier.fillMaxWidth().heightIn(min = PocketSpace.touch).padding(start = if (identity != null) 9.dp else 16.dp, end = 14.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                ProvidePInk(Pocket.colors.ink) {
                    if (identity != null) identity()
                    else PocketDestinationTitle(title, Modifier.weight(1f, fill = false).semantics { heading() })
                }
            }
        }
        actions()
    }
}

/** A failed read or an unsettled command, with the one way out; and the thin bar while a read is in flight. */
@Composable
private fun AssistantStatusRow(issue: String?, unconfirmed: Boolean, loading: Boolean, onRetry: () -> Unit) {
    val c = Pocket.colors
    Column(Modifier.fillMaxWidth()) {
        if (issue != null) PSurface(Modifier.padding(start = 16.dp, end = 16.dp, bottom = 6.dp).fillMaxWidth().testTag("assistant-workspace-error"),
            PocketRadii.control, if (unconfirmed) c.warningSoft else c.dangerSoft, if (unconfirmed) c.ink else c.onDangerSoft) {
            // At large text the sentence takes the full width and the action moves under it.
            if (LocalDensity.current.fontScale > 1.3f) Column(Modifier.padding(start = 14.dp, end = 2.dp), horizontalAlignment = Alignment.End) {
                PText(issue, Modifier.fillMaxWidth().padding(top = 8.dp, end = 12.dp).testTag("assistant-workspace-issue"), style = Pocket.type.bodySmall)
                PTextAction("再试一次", onRetry, Modifier.testTag("assistant-read-retry"))
            } else Row(Modifier.padding(start = 14.dp, end = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                PText(issue, Modifier.weight(1f).padding(vertical = 8.dp).testTag("assistant-workspace-issue"), style = Pocket.type.bodySmall)
                PTextAction("再试一次", onRetry, Modifier.testTag("assistant-read-retry"))
            }
        }
        if (loading) PLinearProgress(null, Modifier.padding(horizontal = 28.dp).padding(bottom = 4.dp).testTag("assistant-loading"))
    }
}

@Composable
private fun AssistantSubpage(title: String, onBack: () -> Unit, notice: @Composable () -> Unit, content: @Composable () -> Unit) {
    PFrame(header = { Column(Modifier.assistantChromeVeil(true)) { AssistantTopBar(title, onBack); notice() } }) { padding ->
        Box(Modifier.fillMaxSize().padding(padding).navigationBarsPadding()) { content() }
    }
}

/** Which rows arrived after the stage was first shown. History never animates; a row rises once, when it is new at the tail. */
private class AssistantArrivals {
    private val known = HashSet<String>()
    private val fresh = HashSet<String>()
    private var primed = false
    fun update(keys: List<String>) {
        if (!primed) { known += keys; primed = true; return }
        val lastKnown = keys.indexOfLast { it in known }
        keys.forEachIndexed { index, key -> if (known.add(key) && index > lastKnown) fresh += key }
    }
    fun take(key: String) = fresh.remove(key)
}

@Composable
private fun Modifier.assistantArrival(fresh: Boolean): Modifier {
    // Rows that were already there get no animation state and no clock.
    if (!fresh || !rememberPocketMotion()) return this
    val progress = remember { Animatable(0f) }
    LaunchedEffect(Unit) { progress.animateTo(1f, PocketMotion.enter()) }
    val rise = with(LocalDensity.current) { PocketMotion.EnterOffsetDp.dp.toPx() }
    return graphicsLayer { alpha = progress.value; translationY = rise * (1f - progress.value) }
}

/**
 * The conversation in the order it is read: the timeline, with each task's card kept under the latest message about
 * it, a waiting request shown inside its task's card, and a finished execution's result inside that card too.
 */
internal fun assistantStageRows(timeline: List<AssistantTimeline>, snapshot: AssistantSnapshot): List<AssistantTimeline> {
    val kept = assistantWorkTasks(snapshot).map { it.id }.toSet()
    val visible = timeline.mapNotNull { row -> when (row) {
        is AssistantTimeline.Task -> row.takeIf { it.task.id in kept }
        is AssistantTimeline.Group -> row.copy(tasks = row.tasks.filter { it.id in kept }).takeIf { it.tasks.isNotEmpty() }
        else -> row
    } }
    val grouped = visible.filterIsInstance<AssistantTimeline.Group>().flatMap { it.tasks }.map { it.id }.toSet()
    val tasks = snapshot.tasks.map { it.id }.toSet()
    val cards = visible.filterIsInstance<AssistantTimeline.Task>().associateBy { it.task.id }
    val anchors = visible.filterIsInstance<AssistantTimeline.Message>().mapNotNull { row ->
        (row.message.taskId ?: snapshot.operations.firstOrNull { it.id == row.message.operationId }?.taskId)
            ?.takeIf { it in cards }?.let { it to row.key }
    }.toMap()
    val anchoredCards = anchors.entries.groupBy({ it.value }, { cards.getValue(it.key) })
    // Legacy completed tasks without a time or message link are history, never a permanent chat footer.
    val historical = setOf(AssistantTaskStatus.Done, AssistantTaskStatus.Failed, AssistantTaskStatus.Paused, AssistantTaskStatus.Unknown)
    val unplaced = visible.filter { row -> row.atMs == null && when (row) {
        is AssistantTimeline.Task -> row.task.id !in anchors && row.task.status in historical
        is AssistantTimeline.Group -> row.tasks.all { it.status in historical }
        else -> false
    } }
    val unplacedKeys = unplaced.map { it.key }.toSet()
    val pending = snapshot.pendingOperations().map { it.id }.toSet()
    return buildList {
        addAll(unplaced)
        visible.forEach { row ->
            if (row.key in unplacedKeys) return@forEach
            when (row) {
                is AssistantTimeline.Task -> if (row.task.id !in anchors) add(row)
                is AssistantTimeline.Message -> { add(row); addAll(anchoredCards[row.key].orEmpty()) }
                is AssistantTimeline.Question -> if (row.operation.id !in pending || row.operation.taskId !in tasks || row.operation.taskId in grouped) add(row)
                is AssistantTimeline.Result -> if (row.operation.taskId !in tasks) add(row)
                // Requests to recover are listed after the conversation, where they are acted on.
                is AssistantTimeline.Recovery, is AssistantTimeline.HandoffRecovery -> Unit
                else -> add(row)
            }
        }
    }.distinctBy { it.key }
}

@Composable
private fun AssistantStage(state: AssistantUiState, workspaces: List<AssistantWorkspaceChoice>, canAct: Boolean, connected: Boolean,
    act: (() -> AssistantAction) -> Unit, navigate: (String) -> Unit, open: (String, String) -> Unit, onBack: () -> Unit,
    onProjectSelected: (AssistantWorkspaceChoice?) -> Unit, notice: @Composable () -> Unit, models: List<NativeModel>, modelPanelVisible: Boolean, nowMs: Long) {
    val snapshot = state.snapshot?.selectedConversation() ?: AssistantSnapshot()
    val presence = rememberAssistantPresence(state, connected)
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val composer = rememberAssistantComposer(state)
    val projectCallback = rememberUpdatedState(onProjectSelected)
    DisposableEffect(Unit) { onDispose { projectCallback.value(null) } }
    val attention = remember(snapshot) { snapshot.attention() }
    val links = LocalThreadLinkBinding.current
    var menu by remember { mutableStateOf(false) }
    var attentionOpen by rememberSaveable { mutableStateOf(false) }
    var tools by rememberSaveable { mutableStateOf(false) }
    var history by remember { mutableStateOf(false) }
    var creatingConversation by rememberSaveable { mutableStateOf(false) }
    var confirm by remember { mutableStateOf<AssistantJobConfirm?>(null) }

    val outgoing = rememberAssistantOutbox(composer, state.sendReceipts)
    LaunchedEffect(composer, state.messages) { composer.outbox.observe(composer.binding, state.messages.filter { it.role == "User" }.map { it.id }.toSet()) }
    val shownMessages = state.messages.map { message -> outgoing.firstOrNull { it.matchesMessage(message.id) }
        ?.let { message.copy(id = "user:${it.messageId}") } ?: message }.distinctBy { it.id }
    val localMessages = outgoing.filter { entry -> !entry.observed && shownMessages.none { entry.matchesMessage(it.id) } }
        .map { AssistantChatMessage("user:${it.messageId}", "User", it.text, it.atMs) }
    val timeline = remember(shownMessages, snapshot, localMessages, state.streamingCoordinatorOpId, state.streamingCoordinatorText, state.streamingCoordinatorMessages, state.liveCoordinatorActivity) {
        assistantTimeline(state.copy(snapshot = snapshot, messages = shownMessages + localMessages)) }
    val rows = remember(timeline, snapshot) { assistantStageRows(timeline, snapshot) }
    val recoveries = snapshot.recoveries.distinct()
    val handoffs = snapshot.operations.filter { it.handoffRecovery != null }.distinctBy { it.id }
    // A message the computer kept but never began is taken up again without being asked, while it is still what the
    // conversation is waiting on. Each is tried once: one that could not be resumed keeps its card and its button.
    var resumed by rememberSaveable(composer.key) { mutableStateOf(listOf<String>()) }
    val selfResuming = handoffs.firstOrNull { assistantHandoffResumesItself(it, rows, nowMs) }
    LaunchedEffect(selfResuming?.id, canAct, snapshot.fresh, state.readError, state.unconfirmedActions, state.pendingActions) {
        val operation = selfResuming ?: return@LaunchedEffect
        val runtime = snapshot.runtimeId.orEmpty()
        if (operation.id in resumed || !canAct || runtime.isBlank() || snapshot.fresh != true || state.readError != null ||
            "assistant/resume" in state.unconfirmedActions || state.busy("assistant/resume", operation.id)) return@LaunchedEffect
        resumed = resumed + operation.id
        act { AssistantActions.resumeHandoff(runtime, operation.id) }
    }
    val lastReply = (rows.lastOrNull { it is AssistantTimeline.Message && it.message.role == "Assistant" } as? AssistantTimeline.Message)?.message
    // Older computers publish one aggregate; current computers stream stable native message rows.
    val streamOp = state.streamingCoordinatorOpId?.takeIf { state.streamingCoordinatorMessages == null && assistantDisplayText(state.streamingCoordinatorText).isNotBlank() &&
        shownMessages.none { message -> message.role == "Assistant" && message.operationId == it } }
    // The computer takes a few seconds to say it has started on a message. Until then the last thing in the
    // conversation is the user's own words with nothing under them, which reads as "not received": a message
    // that has just gone out (not one kept on the phone, refused, or set aside) is shown as being attended to.
    val lastMine = (rows.lastOrNull() as? AssistantTimeline.Message)?.message?.takeIf { it.role == "User" }
    val lastMineHeld = lastMine != null && (handoffs.isNotEmpty() || recoveries.isNotEmpty() ||
        outgoing.any { it.matchesMessage(lastMine.id) && it.status !in setOf("submitted", "accepted") })
    var awaitingReply by remember(composer.key) { mutableStateOf(false) }
    LaunchedEffect(composer.key, lastMine?.id) {
        val remaining = lastMine?.atMs?.let { AssistantCalm.ReplyWaitMillis - (nowMs - it) } ?: 0L
        awaitingReply = remaining > 0
        if (remaining > 0) { pocketPause(remaining); awaitingReply = false }
    }
    val working = connected && state.readError == null && streamOp == null && state.streamCoordinatorEnd == 0L &&
        (snapshot.operations.any { it.phase == AssistantOperationPhase.Running && !it.suspended && it.role == "Coordinator" } || state.streamingCoordinatorOpId != null ||
            (awaitingReply && lastMine != null && !lastMineHeld && snapshot.paused != true))
    val arrivals = remember(composer.key) { AssistantArrivals() }
    arrivals.update(rows.map { it.key } + listOfNotNull(streamOp?.let { "stream" }, "working".takeIf { working }))

    val list = rememberSaveable(composer.key, saver = androidx.compose.foundation.lazy.LazyListState.Saver) { androidx.compose.foundation.lazy.LazyListState() }
    val scope = rememberCoroutineScope()
    val tail = "${state.messages.lastOrNull()?.id}|${rows.lastOrNull()?.key}|${streamOp ?: if (working) "working" else ""}"
    var previousTail by rememberSaveable(composer.key) { mutableStateOf<String?>(null) }
    var moreBelow by rememberSaveable(composer.key) { mutableStateOf(false) }
    // Whether the reader is at the end. Their own scrolling changes it; content growing below them does not.
    var follow by rememberSaveable(composer.key) { mutableStateOf(true) }
    suspend fun toEnd(animated: Boolean) {
        val last = snapshotFlow { list.layoutInfo.totalItemsCount }.first { it > 0 } - 1
        if (animated && motion) list.animateScrollToItem(last) else list.scrollToItem(last)
    }
    LaunchedEffect(list, composer.key) {
        var place: Pair<Any?, Int>? = null
        snapshotFlow {
            Triple(list.layoutInfo.visibleItemsInfo.firstOrNull()?.key to list.firstVisibleItemScrollOffset, list.layoutInfo.totalItemsCount, list.canScrollForward)
        }.collect { (now, count, forward) ->
            if (count == 0) return@collect
            val moved = place != null && place != now
            place = now
            if (!forward) { follow = true; moreBelow = false }
            else if (moved) follow = false
            // A reply growing, Markdown measured late or the keyboard opening, under a reader who is at the end.
            else if (follow && previousTail != null) list.scrollToItem(count - 1)
        }
    }
    LaunchedEffect(tail) {
        if (tail != previousTail) {
            if (previousTail == null || follow) { toEnd(false); moreBelow = false } else moreBelow = true
            previousTail = tail
        }
    }

    Box(Modifier.fillMaxSize()) {
        PFrame(header = {
            Column(Modifier.assistantChromeVeil(true)) {
                AssistantTopBar("口袋助理", onBack, onTitle = { menu = true }, identity = { AssistantIdentity(presence) }) {
                    // A new conversation starts at once, its material kept where the settings say. Choosing another
                    // place for one conversation is in the history sheet.
                    PGlassIconButton(PocketIcons.Add, "新对话", { if (connected && !(snapshot.runtimeId ?: snapshot.scopeId).isNullOrBlank() &&
                        !state.busy("assistant/v2/conversation/create")) act { assistantConversationCreate(null) } }, Modifier.testTag("assistant-new-conversation"))
                }
                notice()
                AssistantAttentionCapsule(attention, { attentionOpen = true })
            }
        }, dock = {
            Column {
                // Offered only once the reply is finished, and only into an empty composer:
                // a tap fills it for editing, it never sends by itself.
                val suggestions = remember(lastReply?.id, lastReply?.text) { lastReply?.let { ReplySuggestions.of(it.text) }.orEmpty() }
                if (suggestions.isNotEmpty() && streamOp == null && !working && composer.draft.isBlank() && connected)
                    AssistantReplySuggestions(suggestions) { composer.edit(it) }
                AssistantInputDock(composer, state.copy(snapshot = snapshot), workspaces, canAct, connected, act, { tools = !tools }, tools, Modifier, models, modelPanelVisible, presence.note)
            }
        }) { padding ->
            AssistantConversation(state, snapshot, rows, recoveries, handoffs, selfResuming?.id?.takeIf { it !in resumed || state.busy("assistant/resume", it) },
                streamOp, working, composer.key, arrivals, list, padding, canAct, connected,
                act, navigate, open, outgoing, { entry -> act { requireNotNull(composer.outbox.retry(entry.key)) } },
                greeting = { AssistantGreeting(snapshot, attention, nowMs, { composer.edit(it) }, { attentionOpen = true }, navigate) }) { confirm = it }
            Box(Modifier.fillMaxSize().padding(padding).testTag("assistant-chat-viewport"))
            if (moreBelow) Box(Modifier.fillMaxSize().padding(padding).padding(bottom = 4.dp), contentAlignment = Alignment.BottomCenter) {
                Box(Modifier.heightIn(min = PocketSpace.touch).testTag("assistant-new-progress")
                    .pocketPressable(role = Role.Button, pressedScale = .96f, highlight = false) { scope.launch { toEnd(true); moreBelow = false } },
                    contentAlignment = Alignment.Center) {
                    PSurface(Modifier.shadow(6.dp, PocketRadii.capsule), PocketRadii.capsule, c.surface, border = BorderStroke(1.dp, c.line)) {
                        Row(Modifier.padding(horizontal = 14.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            PLoopGlyph(MotionGlyphs.ArrowDownNudge, true, Modifier.size(15.dp), c.accent, millis = 1800)
                            PText("查看新进展", style = Pocket.type.labelSmall, maxLines = 1)
                        }
                    }
                }
            }
        }
        if (menu) AssistantOverviewSheet(snapshot, presence, attention, state.busy("assistant/read"), { menu = false }, { attentionOpen = true },
            { history = true; act { assistantConversationList() } }, { act { AssistantActions.read(snapshot.after) } }, navigate)
        if (history) PSheet("历史对话", { history = false }) {
            LazyColumn(Modifier.fillMaxWidth().weight(1f, fill = false).testTag("assistant-history")) {
                item { PRow("新对话", { history = false; act { assistantConversationCreate(null) } }, Modifier.testTag("assistant-history-new"), PocketIcons.Add,
                    enabled = connected && !state.busy("assistant/v2/conversation/create")) }
                item { PRow("新对话，资料放到其他目录", { history = false; creatingConversation = true }, Modifier.testTag("assistant-history-new-folder"), PocketIcons.Folder) }
                items(state.conversations, key = { it.id }) { conversation ->
                    PRow(conversation.title, { history = false; act { assistantConversationSelect(conversation.id) } },
                        Modifier.testTag("assistant-conversation:${conversation.id}"), selected = snapshot.conversationId == conversation.id)
                }
            }
        }
        if (creatingConversation) AssistantFolderSheet(state, "新助理对话", "新建对话",
            connected = connected && !(snapshot.runtimeId ?: snapshot.scopeId).isNullOrBlank(),
            busy = state.busy("assistant/v2/conversation/create"), onDismiss = { creatingConversation = false }, onConfirm = { folder ->
                creatingConversation = false
                act { assistantConversationCreate(folder) }
            })
        if (attentionOpen) AssistantAttentionSheet(attention, state, canAct, act, navigate, open, { confirm = it }, links) { attentionOpen = false }
        if (tools) AssistantToolsSheet(composer, workspaces, canAct, onProjectSelected) { tools = false }
        confirm?.let { AssistantJobConfirmDialog(it, state, canAct, act) { confirm = null } }
    }
}

@Composable
private fun AssistantConversation(state: AssistantUiState, snapshot: AssistantSnapshot, rows: List<AssistantTimeline>, recoveries: List<AssistantRecoveryRequest>,
    handoffs: List<AssistantOperation>, resuming: String?, streamOp: String?, working: Boolean, scope: String, arrivals: AssistantArrivals,
    list: androidx.compose.foundation.lazy.LazyListState, padding: PaddingValues, canAct: Boolean, connected: Boolean, act: (() -> AssistantAction) -> Unit,
    navigate: (String) -> Unit, open: (String, String) -> Unit, outgoing: List<AssistantOutgoingMessage>, retry: (AssistantOutgoingMessage) -> Unit,
    greeting: @Composable () -> Unit, confirm: (AssistantJobConfirm) -> Unit) {
    val c = Pocket.colors
    val runtime = snapshot.runtimeId.orEmpty()
    // Greeted as soon as the conversation is known to be empty; when nothing is known yet, after a moment instead of at once,
    // so a history that is on its way does not arrive over a greeting.
    val unknown = state.loading || snapshot.enabled == null
    val unknownStays = rememberLingering(unknown, AssistantCalm.GreetingMillis)
    val greet = rows.none { it is AssistantTimeline.Message } && state.preparationFailure == null && (!unknown || unknownStays)
    LazyColumn(Modifier.fillMaxSize().testTag("assistant-chat-list"), state = list, verticalArrangement = Arrangement.spacedBy(14.dp),
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = padding.calculateTopPadding() + 8.dp, bottom = padding.calculateBottomPadding() + 10.dp)) {
        if (state.nextBefore != null) item("older") {
            Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                PTextAction("查看更早消息", { act { AssistantActions.read(0, state.nextBefore) } }, Modifier.testTag("assistant-older"),
                    enabled = !state.busy("assistant/read"), tint = c.inkMuted)
            }
        }
        if (greet) item("greeting") { greeting() }
        itemsIndexed(rows, key = { _, row -> row.key }, contentType = { _, row -> row.javaClass.simpleName }) { index, row ->
            val fresh = remember(row.key) { arrivals.take(row.key) }
            Box(Modifier.fillMaxWidth().assistantArrival(fresh)) {
                when (row) {
                    is AssistantTimeline.Message -> {
                        val before = (rows.getOrNull(index - 1) as? AssistantTimeline.Message)?.message
                        val entry = outgoing.firstOrNull { it.matchesMessage(row.message.id) }
                        AssistantMessageRow(row.message, scope, before?.role != row.message.role || before?.authorName != row.message.authorName, entry, connected, retry)
                    }
                    is AssistantTimeline.Task -> AssistantJobInlineCard(row.task, state, canAct, act, navigate, open, confirm)
                    is AssistantTimeline.Group -> AssistantGroupInlineCard(row.group, row.tasks, state, canAct, act, navigate, open, confirm)
                    is AssistantTimeline.Question -> AssistantHumanQuestion(row.operation, runtime, state, canAct, act)
                    is AssistantTimeline.EndedQuestion -> AssistantCard { AssistantEndedQuestion(row.input) }
                    is AssistantTimeline.Delivery -> PText("${row.delivery.label} · ${row.delivery.message}", Modifier.fillMaxWidth().testTag("assistant-delivery:${row.delivery.id}"),
                        style = Pocket.type.labelSmall, color = c.inkMuted, maxLines = 3, overflow = TextOverflow.Ellipsis)
                    is AssistantTimeline.History -> {
                        val op = snapshot.operations.firstOrNull { it.id == row.history.operationId }
                        val member = snapshot.operationMemberId(row.history.operationId, op?.taskId)
                        val source = op?.threadId ?: snapshot.events.lastOrNull { it.operationId == row.history.operationId && it.threadId != null }?.threadId
                        NativeQuestionHistory.from(row.history.item)?.let { history ->
                            HistoricalQuestionRow(history, "assistant:${row.history.id}", snapshot.members.firstOrNull { it.id == member }?.name,
                                if (source != null && runtime.isNotBlank()) ({ open(runtime, source) }) else null)
                        }
                    }
                    is AssistantTimeline.Result -> AssistantResultRow(row.operation, snapshot, navigate)
                    is AssistantTimeline.Activity -> AssistantActivityRow(row.operation, row.verified && connected && state.readError==null,
                        "$scope:${snapshot.conversationId.orEmpty()}")
                    is AssistantTimeline.Recovery, is AssistantTimeline.HandoffRecovery -> Unit
                }
            }
        }
        items(recoveries, key = { "recovery:${it.operationId}:${it.requestId}" }) { request -> AssistantCard { AssistantRecoveryCard(request, runtime, state, canAct, act) } }
        items(handoffs, key = { "handoff:${it.id}" }) { op -> AssistantCard { AssistantHandoffRecoveryCard(op, runtime, state, canAct, act, calm = op.id == resuming) } }
        // What the assistant's own state asks for sits after the conversation, next to the composer, not above a long history.
        // Said by the assistant, where it speaks: the one thing on the computer it cannot put right by itself.
        if (state.preparationFailure != null) item("prepare") {
            Row(Modifier.fillMaxWidth().testTag("assistant-preparation-failure"), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                AssistantAvatar(size = 24.dp)
                AssistantCard(Modifier.weight(1f)) {
                    PText("有件事需要你帮我一下", Modifier.semantics { heading() }, style = Pocket.type.titleSmall)
                    PText(state.preparationFailure!!, style = Pocket.type.body)
                    if (snapshot.startupStages.isNotEmpty()) AssistantStartupStatus(snapshot)
                    PTextAction(snapshot.preparationRetryLabel, { act { AssistantActions.prepare() } }, Modifier.testTag("assistant-prepare"),
                        enabled = connected && "assistant/prepare" !in state.pendingActions)
                }
            }
        }
        if (streamOp != null) item("stream") {
            val fresh = remember { arrivals.take("stream") }
            Column(Modifier.fillMaxWidth().assistantArrival(fresh).testTag("assistant-streaming"), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                AssistantAuthor("助理 · 正在回复", sweep = true)
                AssistantReplyBubble(state.streamingCoordinatorText, "assistant:$scope:stream:$streamOp")
            }
        } else if (working && rows.none { it is AssistantTimeline.Activity &&
                (it.operation.id==snapshot.activeCoordinatorOperationId || it.operation.id==state.streamingCoordinatorOpId ||
                    (it.operation.role=="Coordinator" && it.operation.phase==AssistantOperationPhase.Running)) }) item("working") {
            val fresh = remember { arrivals.take("working") }
            Row(Modifier.fillMaxWidth().assistantArrival(fresh).testTag("assistant-working"),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                AssistantAvatar(size = 24.dp, lively = true)
                PTypingBubble(Modifier.testTag("assistant-typing").semantics { contentDescription = tr("助理正在处理") })
            }
        }
        item("tail") { Spacer(Modifier.height(1.dp)) }
    }
}

/** The assistant's suggested next messages, as chips above the composer. */
@Composable
private fun AssistantReplySuggestions(suggestions: List<String>, pick: (String) -> Unit) {
    val c = Pocket.colors
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 6.dp)
        .testTag("assistant-reply-suggestions"), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        suggestions.forEachIndexed { index, text ->
            PSurface(Modifier.testTag("assistant-reply-suggestion:$index")
                .pocketPressable(role = Role.Button, pressedScale = .96f) { pick(text) },
                PocketRadii.capsule, c.surface, border = BorderStroke(1.dp, c.line)) {
                PText(text, Modifier.padding(horizontal = 14.dp, vertical = 8.dp), style = Pocket.type.labelSmall, color = c.ink, maxLines = 1)
            }
        }
    }
}

/** Who is speaking, once per run of messages. The sweep marks a reply that is still being written. */
@Composable
private fun AssistantAuthor(name: String, sweep: Boolean = false) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        AssistantAvatar(size = 20.dp)
        PText(name, Modifier.reasoningSweep(sweep), style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/** The same incoming bubble holds a live reply and its completed Markdown. */
@Composable
private fun AssistantReplyBubble(text: String, messageKey: String) {
    MarkdownText(ReplySuggestions.strip(assistantDisplayText(text)), messageKey, assistantReferences = true)
}

@Composable
internal fun AssistantMessageRow(message: AssistantChatMessage, scope: String, showAuthor: Boolean,
    outgoing: AssistantOutgoingMessage? = null, connected: Boolean = true, retry: (AssistantOutgoingMessage) -> Unit = {}) {
    val c = Pocket.colors
    if (message.role == "User") Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(4.dp)) {
        if (showAuthor) PText("你", Modifier.padding(end = 6.dp), style = Pocket.type.labelSmall, color = c.inkFaint)
        var failure by remember(message.id) { mutableStateOf(false) }
        Row(Modifier.padding(start = 36.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        if (outgoing?.status == "rejected") PTextAction("!", { failure = !failure }, Modifier.testTag("assistant-send-failure:${outgoing.commandId}")
            .semantics { contentDescription = tr("发送失败，查看原因与重试") }, tint = c.danger)
        if (outgoing != null && outgoing.status !in setOf("accepted", "rejected", "waiting"))
            PDots(Modifier.padding(horizontal = 6.dp).testTag("assistant-send-waiting:${outgoing.commandId}")
                .semantics { contentDescription = tr(if (outgoing.status == "unknown") "正在核对发送结果" else "正在发送") }, dot = 4.dp, color = c.inkMuted)
        PSurface(Modifier.weight(1f, fill = false).testTag("assistant-message:${message.id}"), PocketRadii.card, c.fillStrong) {
            SelectionContainer { ReferenceText(message.text, emptyList(), Modifier.padding(horizontal = 14.dp, vertical = 10.dp), color = c.ink) }
        }
        }
        outgoing?.attachments?.forEach { PText(it.name, Modifier.padding(end = 8.dp), style = Pocket.type.caption, color = c.inkMuted) }
        // Written before the assistant could take it: it is kept and goes by itself, so there is nothing to press.
        if (outgoing?.status == "waiting") PText(if (connected) "稍后送达" else "连上电脑后送达", Modifier.padding(end = 8.dp)
            .testTag("assistant-send-waiting:${outgoing.commandId}"), style = Pocket.type.caption, color = c.inkFaint)
        if (failure && outgoing?.status == "rejected") Row(Modifier.padding(start = 44.dp), verticalAlignment = Alignment.CenterVertically) {
            PText(if (!outgoing.retryAllowed) "原发送失败，旧版本未保存完整发送目标；请复制内容重新交办" else outgoing.reason ?: "这条消息未发送成功", Modifier.weight(1f), style = Pocket.type.caption, color = c.danger)
            if (outgoing.canRetry) PTextAction("重试", { failure = false; retry(outgoing) }, Modifier.testTag("assistant-send-retry:${outgoing.commandId}"), enabled = connected)
        }
    } else Column(Modifier.fillMaxWidth().testTag("assistant-message:${message.id}"), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        if (showAuthor) AssistantAuthor(message.authorName?.takeIf(String::isNotBlank) ?: "助理")
        AssistantReplyBubble(message.text, "assistant:$scope:${message.id}")
    }
}

/** An execution's result that has no task card of its own to sit in. */
@Composable
private fun AssistantResultRow(operation: AssistantOperation, snapshot: AssistantSnapshot, navigate: (String) -> Unit) {
    val c = Pocket.colors
    val failed = operation.phase == AssistantOperationPhase.Failed
    AssistantCard(Modifier.pocketMorphSource("Result:${operation.id}", 20.dp).testTag("assistant-result:${operation.id}")) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            AssistantBadge(if (failed) "遇到问题" else "已完成", failed, if (failed) PTone.Danger else PTone.Positive)
            snapshot.operationMemberId(operation.id, operation.taskId)?.let { id -> snapshot.members.firstOrNull { it.id == id } }?.let { member ->
                PText(member.name, style = Pocket.type.labelSmall, color = c.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        PText(remember(operation.result) { markdownPreview(operation.result.orEmpty()) }, style = Pocket.type.body, maxLines = 3, overflow = TextOverflow.Ellipsis)
        AssistantCardAction("查看完整结果", { navigate("Result:${operation.id}") }, Modifier.testTag("assistant-result-detail:${operation.id}"))
    }
}
