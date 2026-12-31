@file:OptIn(kotlinx.coroutines.FlowPreview::class, androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import androidx.compose.ui.draw.clip
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.animation.core.tween
import androidx.compose.animation.core.spring
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.foundation.gestures.animateScrollBy
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.R
import dev.codexpocket.wire.ExecutionTargetKind
import kotlinx.coroutines.flow.debounce
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.launch
import kotlinx.serialization.json.*
import com.kyant.backdrop.backdrops.rememberLayerBackdrop
import com.kyant.backdrop.backdrops.layerBackdrop

@Composable
internal fun ChatScreen(s: PocketState, repo: PocketRepository, onModels: () -> Unit, onDetail: (TimelineItem) -> Unit, onReferences: () -> Unit, onReadingHistory: (Boolean) -> Unit = {}, onAgent: (String) -> Unit = {}, onComposerAction: (ComposerAction) -> Unit = {}, find: ConversationFindState? = null, onTeam: (String?) -> Unit = {}, onGoal: (() -> Unit)? = null, header: @Composable () -> Unit = {}) {
    val context = LocalContext.current
    val locationKind = LocalExecutionLocation.current?.kind
    val chat = s.selected ?: return
    val tasks = LocalTasks.current
    ObserveThreadHandoff(s, repo)
    DisposableEffect(repo, chat.key) {
        val observation = repo.observeConversation(chat.key)
        onDispose { observation.cancel() }
    }
    key(chat.key.encoded) {
        var composerFocusRequest by remember { mutableIntStateOf(0) }
        val proposedPlan = remember(s.timeline, s.resolvedPlans) { PlanPresentation.latest(s.timeline)?.takeUnless { it.revision in s.resolvedPlans } }
        val dockPlan = proposedPlan?.takeUnless { it.revision in s.dismissedPlans || s.messageEdit != null }
        val planFeedback = dockPlan?.let { plan -> s.planFeedback?.takeIf { it.matches(chat.key, chat.runtimeId, plan) } }
        val composerState = androidx.compose.runtime.saveable.rememberSaveableStateHolder()
        val expansions = remember(s.draft?.expansions) { runCatching { pocketJson.parseToJsonElement(s.draft?.expansions ?: "[]").jsonArray.map { it.jsonPrimitive.content }.toSet() }.getOrDefault(emptySet()) }
        val blockedTurns = remember(s.approvals, s.timeline.activeTurn) { s.approvals.filter { it.runtimeId == chat.runtimeId && it.threadId == chat.key.nativeId && !ConversationPresentation.hookType(it.method) }.mapNotNull { it.params.string("turnId").takeIf(String::isNotBlank) ?: s.timeline.activeTurn }.toSet() }
        val agentLiveStatuses = remember(s.agentStatuses, chat.key) {
            s.agentStatuses.filterKeys { it.computerId == chat.key.computerId && it.configStoreId == chat.key.configStoreId }.mapKeys { it.key.nativeId }
        }
        val projection = remember { TranscriptProjectionMemory() }
        // The page is brought in before its rows are composed: a long conversation costs frames, and they are not
        // taken out of the transition. Projection goes on meanwhile, off the main thread.
        val arriving = LocalPStageArriving.current
        var landed by remember { mutableStateOf(!arriving()) }
        LaunchedEffect(arriving) { snapshotFlow { arriving() }.first { !it }; landed = true }
        val rows = rememberTranscriptRows(chat.key.encoded, s.timeline, expansions, blockedTurns, retained = projection,
            resolvedRequestIds = s.resolvedRequests[chat.runtimeId].orEmpty(), agentLiveStatuses = agentLiveStatuses).takeIf { landed }.orEmpty()
        // A conversation with a team reads its members' turns in place: each member's own conversation is followed while
        // this one is open, projected as its own would be, and set among this one's rows by when each turn began.
        val room = s.teamFor(chat)
        LaunchedEffect(chat.key, room?.members?.map { it.thread }) { repo.followTeam() }
        val memberRows = room?.members.orEmpty().filter { it.begun }.mapNotNull { member ->
            val thread = member.key(chat.key.computerId)
            s.memberTimelines[thread]?.let { timeline -> key(thread.encoded) { thread to rememberTranscriptRows("member:${thread.encoded}", timeline, expansions) } }
        }.toMap()
        val blocks = remember(room, s.memberTimelines, memberRows) { room?.let { TeamTranscript.blocks(it, chat.key.computerId, s.memberTimelines, memberRows) }.orEmpty() }
        // A round of several that the reader folded away is its head alone.
        val shutRounds = remember(expansions) { expansions.filter { it.startsWith("team-round-shut:") }.map { it.removePrefix("team-round-shut:") }.toSet() }
        val entries = remember(rows, s.timeline.turns, blocks, room, shutRounds) { TeamTranscript.merge(rows, s.timeline, blocks, room, shutRounds) }
        val unsent = remember(s.teamOutgoing, chat.key, blocks) { TeamTranscript.unsent(s.teamOutgoing, chat.key, blocks) }
        // Items that have arrived but have not been projected into rows yet are still being read.
        val projecting = (!landed || projection.scope != chat.key.encoded) && s.timeline.items.isNotEmpty()
        val summarized = remember { mutableStateOf<List<TranscriptRow>?>(null) }
        val changeCards = rememberTurnChangeCards(s.timeline, rows, summarized)
        // Rows are projected off the main thread: a conversation with items is not an empty one while that is under way.
        // What members said is content of the conversation too: one in which only they have spoken is not an empty one.
        val teamSaid = blocks.isNotEmpty() || unsent.isNotEmpty()
        val read = conversationReadPresentation(s.conversationLoadState, rows.isNotEmpty() || projecting || teamSaid, s.conversationCached)
        val live = remember(s.timeline) {
            s.timeline.activeTurn?.let { turn -> ConversationPresentation.liveStatus(s.timeline)?.let { turn to it } }
        }
        val reasoning = remember(s.timeline) { ConversationPresentation.liveReasoning(s.timeline) }
        val agents = remember(s.timeline, s.agentStatuses, chat.key) { s.currentAgents() }
        LaunchedEffect(chat.key, s.online, agents.map { it.threadId }) {
            if (s.online) repo.refreshAgentNames().join()
        }
        val agentNames = remember(s.agentChats, chat.key) { s.agentChats.filter { it.key.computerId == chat.key.computerId && it.key.configStoreId == chat.key.configStoreId }
            .associate { it.key.nativeId to it.title } }
        // Keep observation time above the lazy item: scrolling the footer away must not reset it.
        val timing = live?.first?.let { s.timeline.turns[it] }
        val nativeLive = s.online && (s.timeline.status.isBlank() || s.timeline.status in setOf("active", "inProgress", "running")) &&
            s.timeline.activeFlags.none { it in setOf("waitingOnApproval", "waitingOnUserInput") }
        val showSending = s.sendBusy && s.online && live == null && s.timeline.outgoingMessages.none { it.visible } &&
            s.actionStatus["send:${chat.key.encoded}"]?.loading == true
        // A message is edited in its own bubble. Once its turn has been withdrawn there is no bubble left, so the editor takes the tail.
        val messageEdit = s.messageEdit?.takeIf { it.key == chat.key }?.let { edit ->
            MessageEditHost(edit, s.online, s.timeline.activeTurn != null, repo::changeMessageEdit, { repo.submitMessageEdit() }, repo::cancelMessageEdit,
                { repo.checkMessageEdit() }, { repo.prepareMessageEditAgain() }, { repo.stop() })
        }
        val editingRow = messageEdit?.let { host -> rows.firstOrNull { it.kind == TranscriptKind.User && host.owns(it.items.first()) }?.key }
        val editingKey = if (messageEdit == null) null else editingRow ?: "message-edit"
        val keys = remember(entries, unsent, live != null, showSending, editingKey) { listOf("history-control") + entries.map { it.key } + unsent.map { "team-sending:${it.id}" } + listOfNotNull("message-edit".takeIf { editingKey == it }) + listOfNotNull("live-status".takeIf { live != null || showSending }) + listOf("agent-working", "timeline-end") }
        val keySet = remember(keys) { keys.toHashSet() }
        var anchorKey by rememberSaveable { mutableStateOf(s.draft?.scrollItemKey) }
        var anchorOffset by rememberSaveable { mutableIntStateOf(s.draft?.scrollOffset ?: 0) }
        // These arguments only initialise the list. Reading the saved offset on every composition
        // subscribes the whole screen to every pixel of a fling, before the persistence debounce.
        val initialAnchor = remember { TranscriptAnchor(anchorKey, anchorOffset) }
        val initialIndex = remember { initialAnchor.resolve(keys, s.draft?.scrollIndex ?: 0) }
        val list = rememberLazyListState(initialIndex, initialAnchor.offset)
        val minimapState = rememberConversationMinimapState(list, chat.key.encoded)
        val minimapShown = rememberConversationMinimapVisibility(chat.key.encoded, rows, list)
        var following by rememberSaveable { mutableStateOf(s.draft?.followEnd ?: true) }
        // The list is first laid out before its rows have been projected. They are put where the reader left off in the
        // same pass that first measures them, so a conversation never opens at its head and then jumps to its end.
        var placed by remember { mutableStateOf(false) }
        if (!placed && (rows.isNotEmpty() || blocks.isNotEmpty())) SideEffect {
            if (following) list.requestScrollToItem(keys.lastIndex)
            else list.requestScrollToItem(TranscriptAnchor(anchorKey).resolve(keys, s.draft?.scrollIndex ?: 0), anchorOffset)
            placed = true
        }
        val motion = rememberPocketMotion()
        val revealed = remember { androidx.compose.animation.core.Animatable(0f) }
        // Rows go on growing for a few frames after they are first measured (change cards, rendered text) and the end
        // is followed as they do. They are shown once that has come to rest, so they are never seen to shift.
        var settled by remember { mutableStateOf(false) }
        val rowsNow by rememberUpdatedState(rows)
        LaunchedEffect(placed, motion) {
            if (!placed) return@LaunchedEffect
            if (!settled) {
                val start = withFrameNanos { it }
                var still = 0
                var last: List<Any?>? = null
                while (still < 2) {
                    val now = withFrameNanos { it }
                    if (now - start > TranscriptSettleNanos) break
                    val info = list.layoutInfo
                    val end = info.visibleItemsInfo.lastOrNull()
                    val at = listOf(info.totalItemsCount, list.firstVisibleItemIndex, list.firstVisibleItemScrollOffset, end?.index, end?.offset, end?.size)
                    val resting = summarized.value === rowsNow && !list.isScrollInProgress && !(following && list.canScrollForward)
                    still = if (resting && at == last) still + 1 else 0
                    last = at
                }
                settled = true
            }
            if (motion) revealed.animateTo(1f, PocketMotion.enter()) else revealed.snapTo(1f)
        }
        var transcriptContact by remember { mutableStateOf(false) }
        val transcriptGesture = remember(list) { TranscriptGestureState() }
        var jumpJob by remember { mutableStateOf<kotlinx.coroutines.Job?>(null) }
        // An edit made in a bubble holds the transcript still; when it ends the end is followed again, unless the reader moved away meanwhile.
        var followAfterEdit by remember { mutableStateOf(false) }
        val pauseFollowing = {
            jumpJob?.cancel()
            followAfterEdit = false
            if (following) {
                following = false
                // Persist intent immediately, including a drag consumed by a nested tool body.
                repo.scroll(list.firstVisibleItemIndex, list.firstVisibleItemScrollOffset, false,
                    list.layoutInfo.visibleItemsInfo.firstOrNull()?.key as? String)
            }
        }
        var restoredAnchor by remember { mutableStateOf(false) }
        val reportReading by rememberUpdatedState(onReadingHistory)
        val readingHistory = !following
        LaunchedEffect(readingHistory) { reportReading(readingHistory) }
        DisposableEffect(Unit) { onDispose { reportReading(false) } }
        val scope = rememberCoroutineScope()
        // The message being sent leaves the composer's field and lands as its bubble.
        val flight = rememberPSendFlight(chat.key.encoded)
        val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { repo.attach(it) }
        var attachmentSheet by rememberSaveable { mutableStateOf(false) }
        var permissionPanel by remember { mutableStateOf(false) }
        // Another agent's conversation has its agent's modes where Codex's has permissions; none where the agent offers none.
        val agentName = s.agentMark(chat)
        val agentModes = s.agentModesFor(chat)
        val agentMode = composerAgentMode(s)
        var modePanel by remember { mutableStateOf(false) }
        LaunchedEffect(agentModes == null) { if (agentModes == null) modePanel = false }
        var terminalsPanel by remember { mutableStateOf(false) }
        // A page on the computer being looked at, and the port being asked for by hand.
        var previewPort by rememberSaveable { mutableStateOf<Int?>(null) }
        val baseline = remember(chat.key) { mutableStateOf<Pair<Int,PageShot>?>(null) }
        var previewPath by rememberSaveable { mutableStateOf<String?>(null) }
        var previewAsk by remember { mutableStateOf(false) }
        // The page last looked at from this conversation: a swipe goes back to it when no terminal names one.
        var previewLast by rememberSaveable(chat.key.encoded) { mutableStateOf<Int?>(null) }
        val previewPull = rememberPreviewPull()
        val previewModel by repo.previewModel.collectAsState()
        val canPreview = s.online && "preview.v1" in s.capabilities && locationKind != ExecutionTargetKind.ThisPhone
        val runningTerminals = remember(s.terminals, s.timeline, chat.key) { ConversationTerminals.shown(s.terminals, s.timeline, chat.key, s.terminals.readAt) }
        DisposableEffect(terminalsPanel) { repo.watchTerminals(terminalsPanel); onDispose { repo.watchTerminals(false) } }
        // A page one of the running terminals is serving: the capsule above the composer, and a swipe to the left, open it.
        val served = remember(runningTerminals, s.timeline) { runningTerminals.asReversed().firstNotNullOfOrNull { terminal ->
            ConversationTerminals.served(ConversationTerminals.display(s.timeline, terminal), ConversationTerminals.tail(s.timeline, terminal)).firstOrNull() } }
        LaunchedEffect(previewPort) { previewPort?.let { previewLast = it } }
        // A server Codex started detached is no terminal of its own: its address in what Codex last said is all there is.
        // Read when a row arrives or a turn ends, never on every streamed character.
        val mentioned = remember(chat.key, s.timeline.items.size, s.timeline.activeTurn) { PreviewOffers.mentioned(s.timeline) }
        // The turn that last ended, while this was open, having changed files: the page is worth another look.
        val activeTurn = s.timeline.activeTurn
        var watchedTurn by remember(chat.key.encoded) { mutableStateOf(activeTurn) }
        var changedTurn by remember(chat.key.encoded) { mutableStateOf<String?>(null) }
        LaunchedEffect(chat.key.encoded, activeTurn) {
            val over = watchedTurn; watchedTurn = activeTurn
            if (over != null && activeTurn == null && PreviewOffers.changed(s.timeline, over)) changedTurn = over
        }
        // The edge says there is a page once the computer has answered for it, and only while nothing lies over the transcript.
        val pullPort = rememberPreviewOffer(previewPull, chat.key.encoded, canPreview, served, mentioned, previewLast, changedTurn,
            busy = transcriptContact, away = previewPort != null || previewAsk || terminalsPanel || attachmentSheet || permissionPanel || modePanel,
            serves = { repo.previewServes(it) })?.port
        var permissionAnchor by remember { mutableStateOf<androidx.compose.ui.geometry.Rect?>(null) }
        var trigger by remember { mutableStateOf<ComposerTrigger?>(null) }
        LaunchedEffect(trigger?.kind, trigger?.query, s.online, chat.runtimeId) {
            if (trigger != null && s.online && s.supports("references/list")) {
                kotlinx.coroutines.delay(180)
                repo.loadReferences(trigger!!.query).join()
            }
        }
        val suggestionActions = buildSet {
            if (s.online && s.supports("model/list")) add(ComposerAction.Models)
            if (s.online && s.supports("collaborationMode/list") && s.modes.any { it.mode == "plan" }) add(ComposerAction.Plan)
            if (canMutate(s, "thread/goal/set")) add(ComposerAction.Goal)
            if (canMutate(s, "thread/name/set")) add(ComposerAction.Rename)
            if (canMutate(s, "thread/compact/start")) add(ComposerAction.Compact)
            if (s.online && s.supports("references/list")) add(ComposerAction.Files)
        }
        val queryMatches = s.advanced.referencesQuery == trigger?.query
        val suggestions = ComposerSuggestionsState(trigger = trigger, online = s.online,
            loading = trigger != null && s.supports("references/list") && (!queryMatches || s.advanced.referencesLoading),
            data = if (queryMatches) s.advanced.references else emptyList(),
            error = if (queryMatches) s.advanced.referencesError else null,
            unsupported = s.advanced.referencesUnsupported, actions = suggestionActions, codex = agentName == null,
            commands = s.agentCommandsFor(chat), agent = chat.agent, agentName = agentName.orEmpty(), members = s.teamFor(chat)?.members.orEmpty(),
            stash = LocalStash.current?.store?.notes?.collectAsState()?.value.orEmpty())
        var capture by rememberSaveable { mutableStateOf<String?>(null) }
        val camera = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { success ->
            val uri = capture?.let(android.net.Uri::parse)
            if (success && uri != null) repo.attach(listOf(uri))
            else if (uri != null) runCatching { context.contentResolver.delete(uri, null, null) }
            capture = null
        }
        val pending = s.approvals.filter { it.runtimeId == chat.runtimeId && it.threadId == chat.key.nativeId && !ConversationPresentation.hookType(it.method) }
        // What happened while the reader was away is told once as they come back. A conversation being watched is in
        // front of its reader all along, and has no absence to tell about.
        val recap = rememberConversationRecap(chat.key, s.timeline,
            s.online && s.conversationLoadState == ConversationLoadState.Ready && !read.refreshing && !s.busy, repo::recap, repo::keepRecap)
        val recapRow = remember(rows, recap.summary) { recap.summary?.let { ConversationRecaps.row(rows, it) } }
        val finding = find ?: remember { ConversationFindState() }
        val mark = remember { TranscriptMark() }
        val markTint = Pocket.colors.accentSoft
        // The one way to a row a search or a find names: the end is no longer followed, the row is brought to the head
        // of the transcript unless all of it is in view already, and it is marked for a moment.
        val goToRow: (String) -> Unit = { row ->
            val index = keys.indexOf(row)
            if (index >= 0) {
                transcriptGesture.cancelResume(); pauseFollowing()
                jumpJob = scope.launch {
                    val shown = list.layoutInfo.visibleItemsInfo.firstOrNull { it.index == index }
                    if (shown == null || shown.offset < 0 || shown.offset + shown.size > list.layoutInfo.viewportEndOffset - list.layoutInfo.afterContentPadding)
                        list.scrollToItem(index)
                    mark.show(row)
                }
            }
        }
        val olderPages = rows.isNotEmpty() && s.online && (s.supports("thread/turns/list") || s.conversationReadSource == "persisted") && !s.historyExhausted
        val background = Pocket.colors.bg
        val transcriptBackdrop = rememberLayerBackdrop { drawRect(background); drawContent() }
        val density = LocalDensity.current
        var composerHeight by remember { mutableIntStateOf(0) }
        var headerHeight by remember { mutableIntStateOf(0) }
        var statusHeight by remember { mutableIntStateOf(0) }
        val bottomInset = with(density) { composerHeight.toDp() }
        val topInset = with(density) { headerHeight.toDp() }
        val statusInset = if (statusHeight > 0 && (chat.runtimeId.startsWith("history:") || read.failed || s.error != null)) topInset else 0.dp
        ObserveTranscriptDrag(list, transcriptGesture) {
            if (it) { following = true; repo.scroll(list.firstVisibleItemIndex, list.firstVisibleItemScrollOffset, true,
                list.layoutInfo.visibleItemsInfo.firstOrNull()?.key as? String) }
            else pauseFollowing()
        }
        // Moving between valid keys does not change readiness or restart the position observer.
        val anchorReady by remember(keySet) { derivedStateOf {
            restoredAnchor && (following || anchorKey == null || anchorKey in keySet)
        } }
        val latestKeys by rememberUpdatedState(keys)
        val latestKeySet by rememberUpdatedState(keySet)
        LaunchedEffect(list, anchorReady) {
            if (!anchorReady) return@LaunchedEffect
            // Layout can publish before the restoration effect cancels this observer.
            // Check readiness inside the snapshot, before adopting or persisting its first key.
            snapshotFlow {
                if (!restoredAnchor || transcriptContact || minimapState.isInteracting ||
                    list.layoutInfo.totalItemsCount != latestKeys.size ||
                    list.layoutInfo.visibleItemsInfo.any { it.key !in latestKeySet } ||
                    (!following && anchorKey != null && anchorKey !in latestKeySet)) null
                else Triple(list.layoutInfo.visibleItemsInfo.firstOrNull { it.index == list.firstVisibleItemIndex }?.key as? String,
                    list.firstVisibleItemScrollOffset, following)
            }.onEach { position -> position?.let { (key, offset, _) -> if (key != null) { anchorKey = key; anchorOffset = offset } } }
                .debounce(200).collect { position -> position?.let { (key, offset, follow) ->
                if (key != null && restoredAnchor && !transcriptContact && !minimapState.isInteracting)
                    repo.scroll(list.firstVisibleItemIndex, offset, follow, key)
                }
            }
        }
        LaunchedEffect(list, keys, following) {
            // LazyColumn preserves existing keys on prepend/deltas. Restore only on the first
            // nonempty load or when a structural split/merge actually removed our anchor.
            if (rows.isNotEmpty()) {
                if (!following && (!restoredAnchor || anchorKey !in keySet)) {
                    val resolved = ConversationPresentation.anchorKey(rows, anchorKey)
                    val fallback = if (!restoredAnchor) s.draft?.scrollIndex ?: 0 else list.firstVisibleItemIndex
                    restoredAnchor = false
                    // A collapsed process header has a different height than its former child.
                    val restoredOffset = if (resolved == anchorKey) anchorOffset else 0
                    // Keep the saved anchor while contact/minimap/scrolling blocks restoration.
                    // Projection can precede LazyColumn measurement; do not seek its old indices.
                    snapshotFlow { !transcriptContact && !minimapState.isInteracting && !list.isScrollInProgress &&
                        list.layoutInfo.totalItemsCount == keys.size &&
                        list.layoutInfo.visibleItemsInfo.all { it.key in keySet } }.first { it }
                    val restoredIndex = TranscriptAnchor(resolved).resolve(keys, fallback)
                    list.scrollToItem(restoredIndex, restoredOffset)
                    val restoredKey = keys[restoredIndex]
                    snapshotFlow { list.layoutInfo.visibleItemsInfo.any { it.key == restoredKey } &&
                        list.layoutInfo.visibleItemsInfo.all { it.key in keySet } }.first { it }
                    anchorKey = list.layoutInfo.visibleItemsInfo.firstOrNull { it.index == list.firstVisibleItemIndex }?.key as? String ?: restoredKey
                    if (anchorKey !in keySet) anchorKey = restoredKey
                    anchorOffset = list.firstVisibleItemScrollOffset
                    // Commit a structural relocation immediately. It must survive leaving
                    // the screen before the ordinary scrolling debounce expires.
                    repo.scroll(list.firstVisibleItemIndex, anchorOffset, false, anchorKey)
                } else if (!restoredAnchor) {
                    snapshotFlow { list.layoutInfo.totalItemsCount == keys.size }.first { it }
                }
                restoredAnchor = true
            }
        }
        FollowTranscriptEnd(list, { following }, { transcriptContact || minimapState.expanded || minimapState.isInteracting })
        // The bubble being edited stays clear of the keyboard: it is brought up as the keyboard arrives.
        LaunchedEffect(editingKey, composerHeight) {
            val target = editingKey ?: run { if (followAfterEdit) { followAfterEdit = false; following = true }; return@LaunchedEffect }
            if (target == "message-edit") { following = true; return@LaunchedEffect }
            val index = keys.indexOf(target)
            if (index < 0) return@LaunchedEffect
            val resume = following || followAfterEdit
            pauseFollowing()
            followAfterEdit = resume
            val shown = list.layoutInfo.visibleItemsInfo.firstOrNull { it.key == target }
            if (shown == null) { list.scrollToItem(index); return@LaunchedEffect }
            val over = shown.offset + shown.size - (list.layoutInfo.viewportEndOffset - list.layoutInfo.afterContentPadding)
            if (over > 0) list.animateScrollBy(over.toFloat(), PocketMotion.page<Float>().orSnap(android.animation.ValueAnimator.areAnimatorsEnabled()))
        }
        Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal))) {
            BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) {
                val gutter = if (minimapShown) minOf(minimapState.reservedWidth, maxWidth * .18f) else 0.dp
                val transcriptInset = maxOf(16.dp, (maxWidth - gutter - 720.dp) / 2)
                val arrivals = rememberPocketArrivals(chat.key.encoded)
                // Opening or closing a fold ("上 N 条消息") lets its rows fade in or out while the others move to make room.
                // Only then: at any other time rows come and go as the conversation itself does, and are not animated here.
                var folds by remember { mutableIntStateOf(0) }
                var folding by remember { mutableStateOf(false) }
                val foldMotion = rememberPocketMotion()
                LaunchedEffect(folds) { if (folds > 0) { pocketPause(900); folding = false } }
                // While one message is being edited the rest of the conversation steps back.
                val aside = androidx.compose.animation.core.animateFloatAsState(if (editingKey != null) .36f else 1f,
                    PocketMotion.state<Float>().orSnap(rememberPocketMotion()), label = "edit-aside")
                CompositionLocalProvider(LocalMessageEdit provides messageEdit,
                    LocalPreviewOpen provides (if (canPreview) ({ port: Int, path: String -> previewPath = path; previewPort = port }) else null)) {
                val findInset = rememberFindInset(finding, list)
                // Only transcript is captured: the glass composer is a sibling, never its own source.
                LazyColumn(state = list, modifier = Modifier.fillMaxSize().padding(start = gutter, top = statusInset).testTag("chat-transcript")
                    .previewPull(previewPull, pullPort != null && previewPort == null) { pullPort?.let { previewPath = null; previewPort = it } }
                    .transcriptUserGesture(list, transcriptGesture, pauseFollowing, { transcriptContact = it; if (it) jumpJob?.cancel() })
                    .layerBackdrop(transcriptBackdrop), contentPadding = PaddingValues(start = transcriptInset, end = transcriptInset, top = topInset - statusInset + 12.dp + findInset, bottom = bottomInset + 20.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    item(key = "history-control") {
                        if (olderPages) Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                            PocketTextButton(onClick = { transcriptGesture.cancelResume(); pauseFollowing(); repo.older() }, enabled = !s.historyLoading) {
                                PText(stringResource(if (s.historyLoading) R.string.delivery_history_loading else R.string.earlier_messages), style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted)
                            }
                        }
                    }
                    itemsIndexed(entries, key = { _, entry -> entry.key }, contentType = { _, entry ->
                        when (entry) { is TeamEntry.Row -> entry.row.kind; is TeamEntry.Block -> "team-block"; is TeamEntry.Head -> "team-head"; is TeamEntry.Tail -> "team-tail" }
                    }) { index, entry ->
                        if (entry !is TeamEntry.Row) {
                            // What a team did, read where it happened. Only what has just come is seen to part or to come together.
                            val fresh = remember(entry.key) { arrivals.fresh("liquid:${entry.key}", entries.size - index <= 3) }
                            val placed = Modifier.then(if (folding && foldMotion) Modifier.animateItem(PocketMotion.enter(), PocketMotion.state(), PocketMotion.exit()) else Modifier)
                                .pocketArrival(arrivals, entry.key, entries.size - index <= 3, origin = TransformOrigin(0f, 1f)).graphicsLayer { alpha = aside.value * revealed.value }
                            val leadName = agentName ?: "Codex"
                            when (entry) {
                                is TeamEntry.Head -> TeamRoundHead(entry.round, leadName, entry.round.id in shutRounds, fresh, entry.round.blocks.firstOrNull { it.leads }?.let { s.memberTimelines[it.thread] },
                                    s.online, onDetail, onFold = { folding = true; folds++; repo.toggleExpansion("team-round-shut:${entry.round.id}") },
                                    onStop = { repo.teamStop(entry.round.working) }, modifier = placed)
                                // A member's turn. Its steps open as they do in its own conversation.
                                is TeamEntry.Block -> TeamBlockView(entry.block, s.memberTimelines[entry.block.thread], expansions, s.online, repo::toggleExpansion, onDetail,
                                    onMember = { onTeam(it.name) }, modifier = placed, round = entry.round, nested = entry.nested,
                                    onStop = if (s.online) ({ member -> repo.teamStop(member.name) }) else null, onOpen = { member -> repo.openMember(member) })
                                is TeamEntry.Tail -> TeamRoundTail(entry.round, fresh, if (entry.latest && s.online && room != null) teamNext(s, room, entry.round, leadName, repo) else emptyList(), placed)
                                else -> Unit
                            }
                            return@itemsIndexed
                        }
                        val row = entry.row
                        // The turn Pocket begins for the lead when the members it started have finished is nobody's message: it is where they hand back.
                        val concludes = row.kind == TranscriptKind.User && remember(row.key, row.items.firstOrNull()?.text) {
                            row.items.firstOrNull()?.text?.let(PocketContext::split)?.let { (context, words) -> context.concludes && words.isBlank() } == true
                        }
                        if (concludes) {
                            val fresh = remember(row.key) { arrivals.fresh("liquid:${row.key}", entries.size - index <= 3) }
                            TeamConcludeMark(room, agentName ?: "Codex", chat.agent, fresh, Modifier.testTag("transcript-row:${row.key}").graphicsLayer { alpha = aside.value * revealed.value })
                            return@itemsIndexed
                        }
                        // Only the tail can be new: a sent message leaves from the composer's corner, a reply rises from the margin.
                        val tail = entries.size - index <= 2
                        val launch = remember(row.key) { flight.take(row.key, tail && row.kind == TranscriptKind.User) }
                        Column(Modifier.fillMaxWidth().testTag("transcript-row:${row.key}")
                            .then(if (folding && foldMotion) Modifier.animateItem(PocketMotion.enter(), PocketMotion.state(), PocketMotion.exit()) else Modifier)
                            .pocketArrival(arrivals, row.key, tail && launch == null, origin = if (row.kind == TranscriptKind.User) TransformOrigin(1f, 1f) else TransformOrigin(0f, 1f))
                            .graphicsLayer { alpha = (if (row.key == editingKey) 1f else aside.value) * revealed.value }
                            .padding(top = when (row.kind) {
                            TranscriptKind.User -> 16.dp
                            TranscriptKind.Answer -> 10.dp
                            else -> 2.dp
                        }).transcriptMark(mark, row.key, markTint)) {
                            TranscriptRowView(row, chat.key.encoded, row.kind == TranscriptKind.User || row.key in expansions,
                                { if (row.kind == TranscriptKind.Process) { folding = true; folds++ }; repo.toggleExpansion(row.key) }, onDetail,
                                // No one-tap fork under answers: it silently moved the chat to a new desktop thread.
                                // Branch/side chat stay in the "…" menu, where the choice is explicit.
                                {}, false,
                                onPlan = null, activityExpansions = expansions, onActivityExpansion = repo::toggleExpansion, timeline = s.timeline,
                                onReopenPlan = proposedPlan?.takeIf { plan -> row.items.any { it.itemId == plan.itemId && it.turnId == plan.turnId } && PlanPresentation.unavailable(s, plan) == null }
                                    ?.let { plan -> { repo.reopenPlan(plan); following = true } },
                                // Withdrawing a turn to rewrite its message is Codex's; where it is not answered there is no pencil.
                                onEdit = if (s.offers("thread/edit/prepare", chat)) ({ repo.beginMessageEdit(it) }) else null,
                                online = s.online, sendLaunch = launch, sendFlight = flight,
                                onRetrySend = { repo.retryOutgoing(it) }, onCheckSend = { repo.checkCommands() })
                            changeCards[row.key].orEmpty().forEach { summary -> TurnChangesCard(summary, onDetail) }
                        }
                    }
                    // Said to members a moment ago, and not yet told of by their own conversations.
                    items(unsent, key = { "team-sending:${it.id}" }, contentType = { "team-sending" }) { TeamSendingView(it, room, onRetry = { repo.teamRetry(it.id) }, onForget = { repo.teamForget(it.id) }) }
                    if (editingKey == "message-edit" && messageEdit != null) item(key = "message-edit", contentType = "message-edit") {
                        MessageEditBubble(messageEdit, Modifier.padding(start = 48.dp, top = 16.dp))
                    }
                    if (live != null) item(key = "live-status", contentType = "live-status") {
                        LiveTurnStatus(live.first, live.second, reasoning = reasoning, timing = timing, online = nativeLive)
                    } else if (showSending) item(key = "live-status", contentType = "live-status") {
                        Box(Modifier.fillMaxWidth().padding(vertical = 8.dp), contentAlignment = Alignment.CenterEnd) {
                            PSendingBubble("正在发送", Modifier.testTag("live-sending-placeholder"))
                        }
                    }
                    item(key = "agent-working", contentType = "agent-working") { NativeAgentWorkingStrip(agents, onOpen = { repo.showAgentReader() }) }
                    item(key = "timeline-end") { Spacer(Modifier.height(1.dp)) }
                }
                }
                // The picture of the conversation being read stays where the rows will be and gives way to them as they come in.
                ConversationLoading(!settled && (read.skeleton || projecting || placed),
                    Modifier.padding(start = gutter + transcriptInset, end = transcriptInset, top = topInset + 12.dp))
                if (read.empty && live == null && !showSending) Box(Modifier.fillMaxSize().padding(top = topInset, bottom = bottomInset), contentAlignment = Alignment.Center) {
                    Column(Modifier.widthIn(max = 420.dp).padding(30.dp)) {
                        // Another agent's empty conversation opens on who will answer it.
                        if (agentName != null) PAgentWell(chat.agent, selected = true, modifier = Modifier.testTag("conversation-empty-agent"), size = 48.dp)
                        EmptyState(stringResource(R.string.what_working), when (locationKind) {
                            ExecutionTargetKind.ThisPhone -> "在此手机上开始或继续对话。"
                            ExecutionTargetKind.LinuxSsh -> "在手机上继续 SSH 主机里的对话。"
                            ExecutionTargetKind.Computer, null -> stringResource(R.string.continue_chat)
                        })
                    }
                }
                if (minimapShown) ConversationMinimap(rows, keys, list,
                    Modifier.align(Alignment.CenterStart).width(gutter).padding(top = topInset + 8.dp, bottom = bottomInset + 8.dp),
                    backdrop = transcriptBackdrop, onSeek = { transcriptGesture.cancelResume(); pauseFollowing() }, state = minimapState,
                    scope = chat.key.encoded, navigationEpoch = s.historyLoading to s.nextTurns?.toString(), onExpandProcess = repo::expandProcess)
                PreviewPullTab(previewPull, pullPort, maxHeight, topInset + 12.dp, bottomInset + 12.dp, enabled = previewPort == null) {
                    pullPort?.let { previewPath = null; previewPort = it }
                }
                // A layer over the head of the transcript, like the rail and the preview's tab: no row is added, moved or
                // resized for it, and its place does not depend on where the reader is or on what is folded.
                RecapReadThrough(list, keys, recapRow, { transcriptContact || !following }, recap.dismiss)
                ConversationRecapCard(recap.summary.takeIf { settled && !finding.open }, pending.size + s.advanced.asyncQuestions.size,
                    onJump = recapRow?.let { row -> {
                        val index = keys.indexOf(row)
                        if (index >= 0) { transcriptGesture.cancelResume(); pauseFollowing(); jumpJob = scope.launch { list.scrollToItem(index) } }
                        recap.dismiss()
                    } }, onDismiss = recap.dismiss,
                    modifier = Modifier.align(Alignment.TopCenter).padding(start = gutter + transcriptInset, end = transcriptInset, top = topInset + 8.dp).widthIn(max = 720.dp))
                TranscriptMarkEffect(mark)
                // A conversation with nothing to show has no rows to wait for: the search is then told so at once.
                ConversationJumpEffect(repo, chat.key, settled, rows.isEmpty() && !projecting && (read.empty || read.failed), rows, goToRow)
                // Where the recap lies when there is one: the two are never there together.
                ConversationFindBar(finding, rows, keys, list, olderPages, s.historyLoading, s.historyExhausted, onOlder = { repo.older() }, onGo = goToRow,
                    modifier = Modifier.align(Alignment.TopCenter).padding(start = gutter + transcriptInset, end = transcriptInset, top = topInset + 8.dp).widthIn(max = 720.dp))
            CompositionLocalProvider(LocalPocketBackdrop provides transcriptBackdrop, LocalPSendFlight provides flight) {
            Column(Modifier.align(Alignment.TopCenter).fillMaxWidth().onSizeChanged { headerHeight = it.height }) {
                CompositionLocalProvider(LocalPocketClearGlass provides true) {
                val syncLabel = when {
                    s.automaticConnectionLabel(locationKind == ExecutionTargetKind.ThisPhone)!=null ->
                        s.automaticConnectionLabel(locationKind == ExecutionTargetKind.ThisPhone)
                    !s.online || read.failed -> null
                    read.refreshing -> stringResource(R.string.v04_transcript_refreshing)
                    s.busy && s.conversationLoadState != ConversationLoadState.Loading ->
                        if (s.historyLoading) "加载历史中" else "同步中"
                    else -> null
                }
                // A step that passes by itself is not announced; see ConnectionCalm.
                val calm = rememberCalmSyncLabel(syncLabel)
                CompositionLocalProvider(LocalConversationSyncLabel provides calm?.text, LocalConversationSyncQuiet provides (calm?.quiet == true)) { header() }
                ConversationGoalStrip(s.advanced.goal, onGoal)
                AgentRosterChip(agents, s.online, s.busy, onAgent,
                    Modifier.align(Alignment.CenterHorizontally).padding(horizontal = 16.dp, vertical = 2.dp),
                    names = agentNames, onShow = repo::showAgentReader)
                }
                // Each notice is a floating card; do not paint a full-width edge mask.
                Column(Modifier.align(Alignment.CenterHorizontally).widthIn(max = 752.dp).fillMaxWidth()
                    .onSizeChanged { statusHeight = it.height }.testTag("conversation-status")) {
                Column {
                Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
                    ConversationReadStatus(read.copy(skeleton = false), s.conversationLoadError, onRetry = { repo.reloadConversation() })
                }
                Column(Modifier.align(Alignment.CenterHorizontally).widthIn(max = 752.dp).fillMaxWidth().padding(horizontal = 16.dp)) {
                s.error?.takeUnless(::automaticConnectionMessage)?.let { Notice(it, error = true, action = stringResource(R.string.dismiss), onAction = repo::clearError) }
                // Reconnection is automatic. The header says "离线"; the offer to retry by hand comes only when that has gone on a while.
                val offlineLingers = rememberLingering(!s.online && !s.connectionLoading, ConnectionCalm.OfflineNoticeMillis)
                if (offlineLingers) Notice(stringResource(R.string.offline_history), action = stringResource(R.string.reconnect), onAction = repo::reconnect)
                // The visible-conversation observer restores control automatically. Connection
                // progress belongs in the existing header, never a second blocking banner.
                // A recovery that cannot proceed on its own explains why once, in place.
                else if (s.online && chat.isCodex && locationKind != ExecutionTargetKind.ThisPhone && s.conversationRecovery[chat.key]?.terminal == true)
                    ConversationRecoveryNotice(s, onRecover = { repo.takeoverHistory(retryBlocked = true) })
                }
                }
                }
            }
            Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().testTag("chat-bottom-dock").onSizeChanged { composerHeight = it.height }) {
            // One chrome row: "jump to latest" on the start edge, queue/attention on the end edge.
            // Separate floating layers overlapped each other above the composer.
            Row(Modifier.align(Alignment.CenterHorizontally).padding(horizontal = 16.dp).widthIn(max = 720.dp).fillMaxWidth(),
                verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            androidx.compose.animation.AnimatedVisibility(!following && (rows.isNotEmpty() || blocks.isNotEmpty()),
                enter = fadeIn(tween(pocketMotionMillis(160))) + scaleIn(tween(pocketMotionMillis(160)), initialScale = .9f),
                exit = fadeOut(tween(pocketMotionMillis(110))) + scaleOut(tween(pocketMotionMillis(110)), targetScale = .9f)) {
                val jumpLabel = stringResource(R.string.jump_latest)
                PocketGlassSurface(onClick = { transcriptGesture.cancelResume(); jumpJob?.cancel(); jumpJob = scope.launch { following = true; if (keys.lastIndex - list.firstVisibleItemIndex > 30 || !android.animation.ValueAnimator.areAnimatorsEnabled()) list.scrollToItem(keys.lastIndex) else list.animateScrollToItem(keys.lastIndex) } },
                    modifier = Modifier.padding(bottom = 6.dp).semantics { contentDescription = tr(jumpLabel) }, backdrop = transcriptBackdrop, shape = CircleShape, dense = true) {
                    Box(Modifier.size(44.dp), contentAlignment = Alignment.Center) {
                        JumpToLatestGlyph(running = nativeLive && live != null)
                    }
                }
            }
            FlowRow(Modifier.weight(1f),
                horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                // What the conversation left running on the computer: one capsule, and the panel behind it.
                // A page one of them is serving is one tap away.
                PreviewCapsuleSlot(served.takeIf { canPreview }) { previewPath = null; previewPort = it }
                TerminalsCapsuleSlot(runningTerminals.size) { terminalsPanel = true }
            }
            }
            QuestionDock(s, repo::respond, { repo.answerAsyncBatch(it) },
                Modifier.align(Alignment.CenterHorizontally).widthIn(max = 720.dp).padding(horizontal = 16.dp, vertical = 6.dp),
                onClose = repo::closeAsyncQuestions, onRestore = repo::restoreAsyncQuestions, onDelete = repo::deleteAsyncQuestion)
            if (dockPlan != null) PlanConfirmation(dockPlan, PlanPresentation.unavailable(s, dockPlan),
                onImplement = { repo.implementPlan(dockPlan) }, onModify = { repo.beginPlanFeedback(dockPlan) },
                feedback = planFeedback?.text, onFeedbackChange = { repo.editPlanFeedback(dockPlan, it) },
                onSubmitFeedback = { repo.submitPlanFeedback(dockPlan) }, onCancelFeedback = { repo.cancelPlanFeedback(dockPlan) },
                onDismiss = { repo.dismissPlan(dockPlan) },
                modifier = Modifier.align(Alignment.CenterHorizontally).widthIn(max = 720.dp).padding(horizontal = 16.dp, vertical = 6.dp))
            // The conversations this one works with: what it was handed on to, the tasks it gave, where it came from.
            val links = remember(s.collab, chat.key) { s.collabFor(chat) }
            var shownLink by rememberSaveable(chat.key.encoded) { mutableStateOf<String?>(null) }
            androidx.compose.animation.AnimatedVisibility(links.isNotEmpty() && messageEdit == null,
                enter = fadeIn(tween(pocketMotionMillis(160))) + androidx.compose.animation.expandVertically(tween(pocketMotionMillis(200)), expandFrom = Alignment.Bottom),
                exit = fadeOut(tween(pocketMotionMillis(110))) + androidx.compose.animation.shrinkVertically(tween(pocketMotionMillis(180)), shrinkTowards = Alignment.Bottom)) {
                CollabStrip(links, chat, Modifier.padding(top = 2.dp)) { shownLink = it.id }
            }
            links.firstOrNull { it.id == shownLink }?.let { link ->
                CollabDetailSheet(link, chat, { shownLink = null }, onOpen = { repo.openCollab(it) }, onTakeBack = { result ->
                    // What the task came to leads the next message here, for the reader to say what to do with it.
                    val lead = "${link.to.name}：\n$result"
                    repo.editDraft(listOf(s.draft?.text.orEmpty().trimEnd(), lead).filter(String::isNotBlank).joinToString("\n\n") + "\n\n")
                })
            }
            // A member's own conversation says whose it is, and leads back to the one its team works in.
            val memberOf = remember(s.teamRooms, chat.key) { s.teamOf(chat.key) }
            if (memberOf != null && messageEdit == null) {
                val name = memberOf.members.firstOrNull { it.begun && it.key(chat.key.computerId) == chat.key }?.name.orEmpty()
                PTextAction({ repo.openChat(ThreadKey(chat.key.computerId, memberOf.leadStore, memberOf.leadThread)) }, Modifier.padding(horizontal = 8.dp).testTag("team-member-back")) {
                    PIcon(PocketIcons.ArrowBack, null, Modifier.padding(end = 6.dp).size(15.dp), tint = Pocket.colors.inkMuted)
                    PText(tr("这是小组成员 $name 的对话 · 回到主会话"), style = Pocket.type.caption, color = Pocket.colors.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        translate = false)
                }
            }
            // The team of this conversation: its members, each a tap away, and the team itself at the end of the row.
            androidx.compose.animation.AnimatedVisibility(room != null && messageEdit == null,
                enter = fadeIn(tween(pocketMotionMillis(160))) + androidx.compose.animation.expandVertically(tween(pocketMotionMillis(200)), expandFrom = Alignment.Bottom),
                exit = fadeOut(tween(pocketMotionMillis(110))) + androidx.compose.animation.shrinkVertically(tween(pocketMotionMillis(180)), shrinkTowards = Alignment.Bottom)) {
                Column {
                    // A member the lead would have join: let in, changed first, or turned down right here.
                    val proposals = if (s.teamProposals) room?.proposed.orEmpty() else emptyList()
                    PExpand(proposals.isNotEmpty()) {
                        Column(Modifier.padding(horizontal = 16.dp, vertical = 4.dp).widthIn(max = 720.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            proposals.forEach { proposal -> key(proposal.id) {
                                TeamProposalCard(proposal, agentName ?: "Codex", s.online && s.canTeam(chat) && (room?.members?.size ?: 0) < 8,
                                    onJoin = { repo.teamProposal(proposal.id, true) }, onEdit = { onTeam(TeamProposalPage + proposal.id) },
                                    onDecline = { repo.teamProposal(proposal.id, false) })
                            } }
                        }
                    }
                    // Asked by one of the team and not started: said here, decided in the team's sheet.
                    val held = room?.held?.size ?: 0
                    PExpand(held > 0 || room?.notice == "chain_limit") {
                        PTextAction({ onTeam(null) }, Modifier.padding(horizontal = 8.dp).testTag("team-notice")) {
                            PIcon(PocketIcons.PendingActions, null, Modifier.padding(end = 6.dp).size(15.dp), tint = Pocket.colors.warning)
                            PText(if (held > 0) "$held 个请求没有开始，等你决定" else "成员之间已经接力到了上限，接下来叫谁由你来定", style = Pocket.type.caption, color = Pocket.colors.inkMuted,
                                maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                    room?.let { TeamDock(it, chat, Modifier.padding(top = 2.dp), onOpen = { member -> onTeam(member.name) }, onManage = { onTeam(null) }) }
                }
            }
            // Queued messages: inline rows directly above the input, never a separate screen.
            androidx.compose.animation.AnimatedVisibility(s.nativeQueue.isNotEmpty(), Modifier.align(Alignment.CenterHorizontally),
                enter = fadeIn(tween(pocketMotionMillis(160))) + androidx.compose.animation.expandVertically(tween(pocketMotionMillis(200)), expandFrom = Alignment.Bottom),
                exit = fadeOut(tween(pocketMotionMillis(110))) + androidx.compose.animation.shrinkVertically(tween(pocketMotionMillis(180)), shrinkTowards = Alignment.Bottom)) {
                NativeQueue(s, { id, text -> repo.queueEdit(id, text) }, { repo.queueDelete(it) }, { id, before -> repo.queueMove(id, before) },
                    onSteer = { repo.queueSteer(it) }, modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 6.dp).widthIn(max = 720.dp))
            }
            // Editing happens in the message's own bubble; the dock only keeps the keyboard from covering it.
            if (messageEdit != null) Spacer(Modifier.fillMaxWidth().navigationBarsPadding().imePadding().height(8.dp).testTag("message-edit-keyboard-space"))
            if (s.uncertainSend) Row(Modifier.align(Alignment.CenterHorizontally).widthIn(max = 720.dp).padding(horizontal = 20.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PText("正在确认上次发送，草稿已保留", style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted)
                PocketTextButton({ repo.checkCommands() }, enabled = s.online) { PText("查看状态") }
            }
            tasks?.next?.takeIf { it.thread == chat.key }?.let { task ->
                Row(Modifier.padding(horizontal = 20.dp), verticalAlignment = Alignment.CenterVertically) {
                    PText(task.title, Modifier.weight(1f), style = Pocket.type.bodySmall, maxLines = 1)
                    PTextAction("取消关联", { tasks.next = null })
                }
            }
            if (dockPlan == null && s.messageEdit == null) composerState.SaveableStateProvider("normal-composer") { PocketComposer(s.draft?.text.orEmpty(), s.modelSelectionLabel,
                listOfNotNull(s.effort?.let(context::effortLabel), s.mode?.takeUnless { it == "default" }?.let { context.modeLabel(it, it) }).filter(String::isNotBlank).joinToString(" · "),
                s.timeline.activeTurn != null, composerAvailability(s), repo::editDraft, onModels,
                { attachmentSheet = true }, onReferences,
                { if (s.timeline.activeTurn == null) flight.arm(rows.map { it.key }); if (tasks?.next?.thread == chat.key) tasks.send() else repo.send() }, { tasks?.next = null; repo.send(steer = true) }, { repo.stop() }, s.online && s.supports("references/list"),
                attachmentCount = s.attachments.size,
                stableLayout = s.attachments.isNotEmpty(),
                persistent = s.effort == PersistentEffort && isGpt63(s.model.orEmpty()),
                onPermissions = { if (agentMode != null) modePanel = true else { permissionPanel = true; repo.refreshPermissions() } },
                permissionsExpanded = permissionPanel || modePanel,
                permissionLabel = s.permissions.label, offers = composerOffers(s), agentMode = agentMode,
                // With a team in the conversation the field says how a member is reached, and who hears the rest.
                placeholder = if (room != null) "用 @ 叫成员，或直接说给 ${agentName ?: "Codex"}…" else agentName?.let { "给 $it 发消息…" },
                onPermissionAnchor = { permissionAnchor = it },
                suggestions = suggestions, onQuery = { trigger = it }, onReference = repo::insertReferenceAt,
                onSelectAction = { action ->
                    when (action) {
                        ComposerAction.Models -> onModels()
                        ComposerAction.Plan -> repo.chooseMode(if (s.mode == "plan") "default" else "plan")
                        ComposerAction.Files -> onReferences()
                        else -> onComposerAction(action)
                    }
                },
                attachments = {
                    if (s.attachments.isNotEmpty()) AttachmentStrip(s.attachments, repo::attachmentFile, repo::removeAttachment)
                    if (s.advanced.uploadProgress.values.any { it < 1f }) PocketProgressStatus("正在上传附件", Modifier.padding(vertical = 4.dp))
                }, readingHistory = readingHistory, transcriptScrolling = list.isScrollInProgress, focusRequest = composerFocusRequest,
                referenceSpans = remember(s.draft?.text, s.draft?.references) { restoreReferenceDraft(s.draft?.text.orEmpty(), s.draft?.references ?: "[]").spans },
                onTextEdit = { before, after, edit -> repo.editDraft(before, after, edit, s.selected?.key) }) }
            }
            }
            }
        }
        if (terminalsPanel) TerminalsSheet(s, onStop = { repo.stopTerminal(it) }, onDismiss = { terminalsPanel = false },
            onPreview = if (canPreview) ({ port -> terminalsPanel = false; previewPath = null; previewPort = port }) else null)
        if (previewAsk) PreviewPortDialog(remember(s.timeline, served) { (listOfNotNull(served) + s.timeline.items.values.filter { it.type == "commandExecution" }.toList().takeLast(24)
            .flatMap { ConversationTerminals.ports(NativeActivityPresentation.commandOutput(it).takeLast(4_000)) }.asReversed()).distinct().take(4) },
            onOpen = { previewAsk = false; previewPath = null; previewPort = it }, onDismiss = { previewAsk = false })
        // The page as it stood after each turn that changed files. Pictures are taken only of a preview that is open,
        // so which turn the page shows is worked out only then.
        val keptPages by repo.pages.captures.collectAsState()
        LaunchedEffect(chat.key) { kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) { repo.pages.read(chat.key) } }
        val pageDue = if (previewPort == null) null else remember(s.timeline.items.size, s.timeline.activeTurn, s.timeline.completedTurns.size) { PageTimelines.due(s.timeline) }
        val pageTimeline = PageTimelineLink(pageDue, keptPages[chat.key].orEmpty(),
            onCapture = { order, shot -> previewPort?.let { port -> repo.keepPage(chat.key, pageCapture(order, port, shot), shot.image) } },
            picture = { capture, side -> readPagePicture(repo.pages.file(chat.key, capture), side) })
        val previewModels = remember(s.models) { PreviewReview.models(s.models) }
        // What the conversation is doing is worked out only while a preview is open over it.
        val previewWork = if (previewPort == null) PreviewWork() else remember(s.timeline, s.sendBusy, pending.size, agentName) { PreviewWorks.of(s.timeline, s.sendBusy, pending.size, agentName ?: "Codex") }
        PreviewHost(previewPort, open = { repo.openPreview(it) }, onClose = { previewPort = null }, path = previewPath, link = PreviewLink(
            baseline = baseline,
            onDraft = { text, pictures -> repo.previewToDraft(text, pictures) },
            onSend = { text, pictures -> repo.previewSend(text, pictures) },
            blocked = PreviewWorks.blocked(s.online, previewWork, s.draft?.text.orEmpty(), s.attachments.size, s.uncertainSend, agentName ?: "Codex"),
            work = previewWork, approvals = pending,
            answerable = s.online && s.approvalsFresh && !s.busy && s.runtimes.any { it.id == chat.runtimeId && it.online },
            onRespond = { approval, response -> repo.respond(approval, response) },
            evaluate = if (repo.previewEvaluable(s)) ({ page, picture, choice -> repo.previewEvaluate(page, picture, choice) }) else null,
            models = previewModels, choice = remember(previewModel, previewModels, s.model, s.effort) { PreviewReview.choice(previewModel, previewModels, s.model, s.effort) },
            efforts = PreviewReview.OPTIONS in s.capabilities, onChoice = repo::choosePreviewModel, saved = previewModel,
            conversation = s.model?.takeIf { id -> previewModels.any { it.model == id } }, code = PreviewReview.CODE in s.capabilities,
            timeline = pageTimeline))
        if (permissionPanel) PermissionPanel(s.permissions, s.online, s.timeline.activeTurn != null,
            onDismiss = { permissionPanel = false }, onRefresh = { repo.refreshPermissions() }, onSelect = { repo.choosePermission(it) }, anchor = permissionAnchor)
        if (modePanel && agentModes != null && agentName != null) AgentModePanel(agentName, agentModes, s.canSetAgentMode(chat), agentId = chat.agent,
            pending = chat.key in s.agentModePending, note = when {
            chat.key in s.agentModePending -> "正在切换模式"
            !s.online -> "连接电脑后可切换模式"
            s.uncertainSend -> "先确认上一条消息的发送结果"
            !s.canSetAgentMode(chat) -> "等待 $agentName 就绪"
            else -> null
        }, onDismiss = { modePanel = false }, onSelect = { modePanel = false; repo.setAgentMode(it) }, anchor = permissionAnchor)
        var comparing by remember { mutableStateOf(false) }
        if (comparing) ComparePicker(null, { comparing = false }, pageTimeline) { note, pictures ->
            if (repo.state.value.selected?.key == chat.key) repo.previewToDraft(note, pictures)
        }
        if (attachmentSheet) AttachmentActionSheet(s.currentModel?.images == true, onDismiss = { attachmentSheet = false }, onCamera = {
            attachmentSheet = false
            runCatching { captureUri(context).also { capture = it.toString(); camera.launch(it) } }.onFailure { capture = null; repo.reportError(context.getString(R.string.v02_camera_unavailable)) }
        }, onImages = { attachmentSheet = false; picker.launch(arrayOf("image/jpeg", "image/png", "image/webp")) }, onText = { attachmentSheet = false; picker.launch(arrayOf("text/plain", "text/markdown", "application/json")) },
            onPreview = if (canPreview) ({ attachmentSheet = false; previewAsk = true }) else null,
            onCompare = { attachmentSheet = false; comparing = true },
            onWidget = if (s.supports("turn/start")) ({ attachmentSheet = false
                WidgetOwner(repo,chat.key,"").adopt(widgetHint)
            }) else null)
    }
}

/** The longest a conversation's rows are held back while they come to rest. After that they are shown as they are. */
private const val TranscriptSettleNanos = 900_000_000L

/**
 * A conversation still being read, drawn over the place its rows will take. It holds back a moment, so a
 * conversation that opens at once never flashes it, and fades as the rows arrive instead of vanishing.
 */
@Composable
internal fun ConversationLoading(reading: Boolean, modifier: Modifier = Modifier) {
    val motion = rememberPocketMotion()
    val shown = remember { androidx.compose.animation.core.Animatable(1f) }
    var present by remember { mutableStateOf(false) }
    LaunchedEffect(reading, motion) {
        if (reading) {
            if (!present) { pocketPause(150); present = true }
            shown.snapTo(1f)
        } else if (present) {
            shown.animateTo(0f, PocketMotion.exit<Float>().orSnap(motion))
            present = false
        }
    }
    if (present) PChatSkeleton(modifier.graphicsLayer { alpha = shown.value }.testTag("conversation-skeleton").padding(vertical = 16.dp),
        label = stringResource(R.string.v04_transcript_loading))
}

/** Read status belongs to the selected transcript; cached rows remain mounted throughout retry. */
@Composable
internal fun ConversationReadStatus(read: ConversationReadPresentation, error: String?, onRetry: () -> Unit) {
    var showSkeleton by remember { mutableStateOf(false) }
    LaunchedEffect(read.skeleton) {
        showSkeleton = false
        if (read.skeleton) { kotlinx.coroutines.delay(150); showSkeleton = true }
    }
    Column(Modifier.fillMaxWidth()) {
        // Shapes echo a real transcript and arrive one after another: a right-aligned request, then prose lines and a work-log line.
        if (read.skeleton && showSkeleton) PChatSkeleton(Modifier.testTag("conversation-skeleton").padding(vertical = 16.dp),
            label = stringResource(R.string.v04_transcript_loading))
        androidx.compose.animation.AnimatedVisibility(read.failed,
            enter = androidx.compose.animation.fadeIn(tween(pocketMotionMillis(180))),
            exit = androidx.compose.animation.fadeOut(tween(pocketMotionMillis(180)))) {
            ReadFailureCard(error?.takeIf(String::isNotBlank) ?: stringResource(R.string.v04_transcript_failed), onRetry)
        }
    }
}

/** Opaque floating card: the transcript never shows through, and one message is shown at a time. */
@Composable
private fun ReadFailureCard(message: String, onRetry: () -> Unit) {
    PSurface(Modifier.fillMaxWidth().padding(top = 6.dp).testTag("conversation-read-failed"), shape = RoundedCornerShape(20.dp),
        // Hairline instead of an elevation shadow: the 6dp shadow drew a dark band along the card's left edge.
        color = Pocket.colors.surface,
        border = androidx.compose.foundation.BorderStroke(.5.dp, Pocket.colors.line.copy(alpha = .7f))) {
        Row(Modifier.padding(start = 14.dp, end = 6.dp, top = 8.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(28.dp).clip(PocketOval).background(Pocket.colors.dangerSoft), contentAlignment = Alignment.Center) {
                PIcon(PocketIcons.ErrorOutline, null, Modifier.size(16.dp), tint = Pocket.colors.danger)
            }
            // Three lines: why another agent could not be started names the agent twice and what to do about it.
            PText(message, Modifier.weight(1f).padding(horizontal = 10.dp), style = Pocket.type.bodySmall,
                color = Pocket.colors.ink, maxLines = 3, overflow = TextOverflow.Ellipsis)
            PocketTextButton(onClick = onRetry) { PText(stringResource(R.string.v04_transcript_retry)) }
        }
    }
}

/** The goal the conversation works towards, as set on the computer or from this phone: shown under the header while there is one, and a tap opens it. */
@Composable
internal fun ConversationGoalStrip(goal: JsonObject?, onOpen: (() -> Unit)?) {
    val objective = goal?.string("objective")?.trim().orEmpty()
    if (goal == null || objective.isEmpty()) return
    val paused = goal.string("status") == "paused"
    val c = Pocket.colors
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 2.dp).clip(PocketRadii.card).background(c.sunken)
        .then(if (onOpen != null) Modifier.clickable { onOpen() } else Modifier).testTag("conversation-goal").padding(horizontal = 12.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        PIcon(PocketIcons.Checklist, null, Modifier.size(15.dp), tint = if (paused) c.inkMuted else c.accent)
        PText(objective, Modifier.weight(1f), style = Pocket.type.caption, color = if (paused) c.inkMuted else c.ink, maxLines = 2,
            overflow = TextOverflow.Ellipsis, translate = false)
        if (paused) PText("已暂停", style = Pocket.type.caption, color = c.inkMuted)
    }
}
