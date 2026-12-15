package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import android.os.SystemClock
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.withInfiniteAnimationFrameNanos
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.input.key.*
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import com.kyant.backdrop.Backdrop
import com.kyant.backdrop.backdrops.rememberLayerBackdrop
import com.kyant.backdrop.backdrops.layerBackdrop
import dev.codexpocket.app.data.TranscriptKind
import dev.codexpocket.app.data.TranscriptRow
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.math.roundToInt

private val MinimapInset = 8.dp
private data class MinimapSeekRequest(val target: MinimapTarget?, val flush: Boolean, val serial: Long, val intent: Long,
    val commitHidden: Boolean = false)

/**
 * Loaded folded overview. Share [state] with the host and reserve [ConversationMinimapState.reservedWidth]
 * in the transcript's measured constraints (24dp collapsed, 48dp expanded), not in content padding.
 * [keys] is the complete ordered LazyColumn key snapshot including chrome. Keep this rail below the
 * header and above the composer/IME. Its width and the host's reservation use the same 240ms motion.
 *
 * Capture only the transcript LazyColumn into [backdrop]. The rail and the place it names beside itself
 * ([MinimapPlaceName], drawn past the rail's own edge, over the transcript) must be siblings outside that capture,
 * and nothing between the rail and the page may clip. Samples include loaded hidden process children; the
 * overview itself never expands the transcript. [scope] identifies the native conversation and
 * [navigationEpoch] changes on pagination/reset. [onExpandProcess] must add, never toggle, an owner.
 * [onSeek] fires before an expansion/scroll and never restores the host's following intent.
 * [ConversationMinimapState.isInteracting] includes the queued final release, for host end detection.
 */
@Composable
internal fun ConversationMinimap(
    rows: List<TranscriptRow>,
    keys: List<String>,
    listState: LazyListState,
    modifier: Modifier = Modifier,
    backdrop: Backdrop? = LocalPocketBackdrop.current,
    onSeek: () -> Unit = {},
    state: ConversationMinimapState = rememberConversationMinimapState(listState),
    scope: String = "",
    navigationEpoch: Any? = null,
    onExpandProcess: (String) -> Unit = {},
) {
    val samples = remember(listState, scope) { MinimapSampleCache() }
    val map = remember(rows, keys, samples) { ConversationMinimapMap(rows, keys, samples) }
    val latestMap by rememberUpdatedState(map)
    val latestKeys by rememberUpdatedState(keys)
    val reportSeek by rememberUpdatedState(onSeek)
    val expandProcess by rememberUpdatedState(onExpandProcess)
    val preferences = rememberPocketGlassPreferences()
    val requests = remember(listState, state, scope, navigationEpoch) { Channel<MinimapSeekRequest>(Channel.CONFLATED) }
    var requestSerial by remember(requests) { mutableLongStateOf(0L) }
    var intentSerial by remember(requests) { mutableLongStateOf(0L) }
    fun request(target: MinimapTarget?, flush: Boolean = false, commitHidden: Boolean = flush) {
        if (state.navigationToken !== requests) return
        requestSerial++
        state.seeking = target != null
        state.seekKey = target?.key
        requests.trySend(MinimapSeekRequest(target, flush, requestSerial, intentSerial, commitHidden))
    }
    DisposableEffect(requests) {
        state.navigationToken = requests
        onDispose {
            requests.close()
            if (state.navigationToken === requests) {
                state.navigationToken = null
                state.seeking = false; state.seekKey = null; state.held = false; state.previewKey = null; state.focused = false
            }
        }
    }
    LaunchedEffect(map, state, requests) {
        if (map.entries.isEmpty()) { request(null); state.collapse() }
        else {
            if (state.previewKey != null && map.slot(state.previewKey!!) == null) state.previewKey = null
            if (state.seekKey != null && map.slot(state.seekKey!!) == null) request(null)
        }
    }
    LaunchedEffect(listState, requests) {
        val coalescer = MinimapSeekCoalescer()
        var activeIntent = -1L
        requests.receiveAsFlow().collectLatest { request ->
            var dispatched: MinimapTarget? = null
            var finished = false
            try {
                if (request.intent != activeIntent) {
                    coalescer.cancel()
                    activeIntent = request.intent
                }
                val requested = request.target
                if (requested == null) { coalescer.cancel(); return@collectLatest }
                // While dragging, a hidden item targets its folded process header.
                // Release must still commit the expansion even for the same native key.
                if (request.commitHidden && latestMap.seekPlan(requested, true)?.expandProcessKey != null)
                    coalescer.abandon(requested)
                var target = coalescer.offer(requested, SystemClock.uptimeMillis(), request.flush)
                if (target == null) {
                    delay(coalescer.waitMillis(SystemClock.uptimeMillis()))
                    target = coalescer.take(SystemClock.uptimeMillis())
                }
                val resolvedTarget = target ?: return@collectLatest
                dispatched = resolvedTarget
                // Resolve after the cadence delay and again after measurement. Never retain an
                // index through pagination/reflow or substitute another row for a folded target.
                val plan = latestMap.seekPlan(resolvedTarget, request.commitHidden) ?: return@collectLatest
                reportSeek()
                if (plan.expandProcessKey != null) {
                    expandProcess(plan.expandProcessKey)
                    // Projection is asynchronous. Wait until its exact key snapshot has reached
                    // LazyColumn measurement before scrolling; never guess an old numeric index.
                    val ready = withTimeoutOrNull(2_000L) {
                        snapshotFlow { latestMap.slot(resolvedTarget.key) == null ||
                            (latestMap.listIndex(resolvedTarget.key) != null &&
                                listState.layoutInfo.totalItemsCount == latestKeys.size) }.first { it }
                    }
                    if (ready != true) return@collectLatest
                }
                val index = latestMap.listIndex(plan.scrollKey) ?: return@collectLatest
                // A visible exact-key row already has a measured height. Seek straight to its
                // fraction instead of composing its top only to immediately scroll away again.
                val known = if (plan.expandProcessKey == null && plan.scrollKey == resolvedTarget.key)
                    listState.layoutInfo.visibleItemsInfo.firstOrNull { it.key == plan.scrollKey && it.index == index }
                else null
                var initialOffset = if (known != null && resolvedTarget.withinRow > 0f)
                    (known.size * resolvedTarget.withinRow).toInt().coerceIn(0, (known.size - 1).coerceAtLeast(0))
                else 0
                val began = SystemClock.uptimeMillis()
                listState.scrollToItem(index, initialOffset)
                // Laying out rows never shown before is what a seek costs; the gesture reads this to decide
                // whether the transcript can keep up with a moving finger.
                state.seekCostMillis = SystemClock.uptimeMillis() - began
                // A shrinking row can put the old offset beyond its new end. Recover the same
                // key's height before correcting its fraction, as for an unmeasured target.
                if (initialOffset > 0 && listState.layoutInfo.visibleItemsInfo.none { it.key == plan.scrollKey }) {
                    initialOffset = 0
                    listState.scrollToItem(latestMap.listIndex(plan.scrollKey) ?: return@collectLatest)
                }
                val measured = withTimeoutOrNull(2_000L) {
                    snapshotFlow { listState.layoutInfo.visibleItemsInfo.firstOrNull { it.key == plan.scrollKey } }.first { it != null }
                } ?: return@collectLatest
                if (resolvedTarget.withinRow > 0f && plan.scrollKey == resolvedTarget.key) {
                    val offset = (measured.size * resolvedTarget.withinRow).toInt()
                        .coerceIn(0, (measured.size - 1).coerceAtLeast(0))
                    val currentIndex = latestMap.listIndex(plan.scrollKey) ?: return@collectLatest
                    // Width reflow/streaming may have changed the size during that first seek.
                    if (offset != initialOffset || currentIndex != index) listState.scrollToItem(currentIndex, offset)
                }
                finished = true
            } finally {
                // Release can cancel an identical request before its offset is applied.
                if (!finished) dispatched?.let(coalescer::abandon)
                if (state.navigationToken === requests && request.serial == requestSerial) { state.seeking = false; state.seekKey = null }
            }
        }
    }
    // While the rail is held, and for a moment after, the frames are watched: one that comes late was held up by the
    // seek before it. The gesture reads the sum to decide whether the transcript can follow a moving finger.
    // (An open-ended frame loop: under test the framework ends it, as it does any endless animation.)
    LaunchedEffect(state, state.held) {
        var last = withInfiniteAnimationFrameNanos { it }
        val until = if (state.held) Long.MAX_VALUE else last + MinimapWatchAfterMillis * 1_000_000
        while (last < until) {
            val frame = withInfiniteAnimationFrameNanos { it }
            state.strainMillis = (state.strainMillis + minimapFrameStrain((frame - last) / 1_000_000)).coerceAtMost(10_000L)
            last = frame
        }
    }
    if (map.entries.isEmpty()) return
    // The viewport is read while drawing and placing, never while composing: scrolling redraws the rail, it does
    // not rebuild it.
    val viewportState = remember(map, listState) {
        derivedStateOf {
            val info = listState.layoutInfo
            map.viewport(info.visibleItemsInfo.map { MinimapVisibleRow(it.key, it.offset, it.size) },
                maxOf(0, info.viewportStartOffset), info.viewportEndOffset - info.afterContentPadding, info.reverseLayout)
        }
    }
    val latestViewportState by rememberUpdatedState(viewportState)
    val hasViewport by remember(viewportState) { derivedStateOf { viewportState.value != null } }
    val density = LocalDensity.current
    val insetPx = with(density) { MinimapInset.toPx() }
    val thumbHeightPx = with(density) { MinimapThumbHeight.toPx() }
    val motion = rememberPocketMotion()
    val settleScope = rememberCoroutineScope()
    val colors = Pocket.colors
    val railBackground = colors.bg
    val inkBackdrop = rememberLayerBackdrop { drawRect(railBackground); drawContent() }
    var railHeight by remember { mutableIntStateOf(0) }
    val expandedMarks = remember(map, railHeight, density) {
        minimapMarks(map, null, with(density) { 48.dp.toPx() }, railHeight.toFloat(), density.density, expanded = true)
    }
    val latestExpandedMarks by rememberUpdatedState(expandedMarks)

    // The rail is clipped to its gutter. The place it names is its sibling, outside that clip.
    Box(modifier.width(state.reservedWidth).fillMaxHeight()) {
    BoxWithConstraints(Modifier.fillMaxSize().clipToBounds()
        .onSizeChanged { railHeight = it.height }
        .testTag("conversation-minimap")
        .semantics(mergeDescendants = true) {
            contentDescription = tr("对话缩略图")
            stateDescription = tr(if (state.expanded) "已展开" else "已收起")
            progressBarRangeInfo = ProgressBarRangeInfo(latestViewportState.value?.start ?: 0f, 0f..1f)
            onClick(if (state.expanded) "收起对话缩略图" else "展开对话缩略图") {
                if (state.expanded) state.collapse() else state.expand()
                true
            }
            setProgress { fraction ->
                val target = latestMap.targetAt(fraction)
                if (target == null) false else {
                    intentSerial++
                    state.expand()
                    request(target, flush = true)
                    true
                }
            }
        }
        .onKeyEvent { event ->
            if (event.type != KeyEventType.KeyDown) false else when (event.key) {
                Key.Enter, Key.Spacebar -> { if (state.expanded) state.collapse() else state.expand(); true }
                Key.Escape -> { state.collapse(); true }
                Key.DirectionUp, Key.DirectionDown, Key.MoveHome, Key.MoveEnd -> {
                    intentSerial++
                    val current = latestViewportState.value?.start ?: 0f
                    val step = 1f / latestMap.entries.size
                    val fraction = when (event.key) {
                        Key.MoveHome -> 0f
                        Key.MoveEnd -> 1f
                        Key.DirectionUp -> current - step
                        else -> current + step
                    }
                    state.expand()
                    request(latestMap.targetAt(fraction), flush = true)
                    true
                }
                else -> false
            }
        }
        .onFocusChanged { state.focused = it.hasFocus; state.touch() }
        .focusable()
        .pointerInput(listState, state, density, railHeight, scope, navigationEpoch) {
            awaitEachGesture {
                val down = awaitFirstDown()
                val gestureMap = latestMap
                val wasExpanded = state.expanded
                val initialViewport = latestViewportState.value
                val trackInset = insetPx.coerceAtMost(size.height / 4f)
                val trackHeight = (size.height - 2f * trackInset).coerceAtLeast(1f)
                fun fraction(y: Float) = ((y - trackInset) / trackHeight).coerceIn(0f, 1f)
                val thumb = minimapThumb(initialViewport, size.height.toFloat(), trackInset, thumbHeightPx, fixed = true)
                val grabbedThumb = wasExpanded && thumb != null && down.position.y in thumb.top..(thumb.top + thumb.height)
                val grabOffset = if (grabbedThumb) down.position.y - thumb!!.top else 0f
                val tick = if (wasExpanded) minimapTickAt(latestExpandedMarks, density.density, down.position.y)
                    ?.let { gestureMap.targetForKey(it.key) } else null
                var dragged = false
                var previewShown = false
                var completed = false
                var lastTarget: MinimapTarget? = null
                // A seek is owed: the finger moved on before the next one was due.
                var waiting = false
                var lastSeekAt = Long.MIN_VALUE / 2
                // The transcript has been seen to lag under this finger; the place stays named until it is let go.
                var behind = false
                val pressedAt = SystemClock.uptimeMillis()
                state.held = true
                intentSerial++
                request(null)
                state.touch()
                // Touch is the Codex-style inspection gesture. Width only changes after a tap
                // has completed, never under a held finger or during a collapsed scrub.
                fun previewAt(y: Float) {
                    val target = gestureMap.userTargetAt(fraction(y), 10f * density.density / trackHeight)
                    state.previewKey = target?.key?.takeIf { latestMap.slot(it) != null }
                    state.previewFraction = fraction(y)
                }
                if (!wasExpanded) previewAt(down.position.y)
                down.consume()
                try {
                    while (true) {
                        val elapsed = (SystemClock.uptimeMillis() - pressedAt).coerceAtLeast(0)
                        val event = if (wasExpanded && tick != null && !dragged && !previewShown) {
                            withTimeoutOrNull((viewConfiguration.longPressTimeoutMillis - elapsed).coerceAtLeast(1)) { awaitPointerEvent() }
                        } else if (waiting) withTimeoutOrNull(MinimapSettleMillis) { awaitPointerEvent() }
                        else awaitPointerEvent()
                        if (event == null && waiting) {
                            // The finger has come to rest: the transcript is taken to where the thumb is.
                            waiting = false
                            lastSeekAt = SystemClock.uptimeMillis()
                            state.strainMillis = 0L
                            request(lastTarget)
                            continue
                        }
                        if (event == null) {
                            if (latestMap.slot(tick!!.key) != null) {
                                state.previewKey = tick.key
                                state.previewFraction = fraction(down.position.y)
                            }
                            previewShown = true
                            continue
                        }
                        val change = event.changes.firstOrNull { it.id == down.id }
                        if (change == null || change.isConsumed || event.changes.count { it.pressed } > 1) break
                        val delta = change.position - down.position
                        if (!dragged && delta.getDistance() > viewConfiguration.touchSlop) {
                            dragged = true
                            if (wasExpanded) state.previewKey = null
                        }
                        if (!wasExpanded && change.pressed) previewAt(change.position.y)
                        if (wasExpanded && dragged) {
                            val targetFraction = if (grabbedThumb) minimapDragFraction(initialViewport!!, thumb!!,
                                size.height.toFloat(), trackInset, grabOffset, change.position.y) else fraction(change.position.y)
                            lastTarget = gestureMap.targetAt(targetFraction)
                            // The thumb is under the finger in this very frame, whatever the transcript costs to follow.
                            val carried = thumb?.height ?: thumbHeightPx.coerceAtMost(trackHeight)
                            state.dragTop = (if (grabbedThumb) change.position.y - grabOffset else change.position.y - carried / 2f)
                                .coerceIn(trackInset, (size.height - trackInset - carried).coerceAtLeast(trackInset))
                            // The transcript follows as often as its seeks can be afforded (see MinimapSeekShare),
                            // and at once when the finger rests or lets go.
                            val now = SystemClock.uptimeMillis()
                            val spacing = minimapSeekSpacing(maxOf(state.seekCostMillis, state.strainMillis))
                            if (spacing == null) behind = true
                            val due = !change.pressed || (spacing != null && now - lastSeekAt >= spacing)
                            waiting = !due
                            state.previewKey = lastTarget?.key?.takeIf { (behind || latestMap.listIndex(it) == null) && latestMap.slot(it) != null }
                            state.previewFraction = targetFraction
                            if (due) { lastSeekAt = now; state.strainMillis = 0L; request(lastTarget, flush = !change.pressed) }
                        }
                        change.consume()
                        if (!change.pressed) {
                            val inside = change.position.x in 0f..size.width.toFloat() && change.position.y in 0f..size.height.toFloat()
                            val hiddenTick = tick?.key?.let { gestureMap.listIndex(it) == null } == true
                            if (wasExpanded && !dragged && inside && (!grabbedThumb || hiddenTick) && (!previewShown || hiddenTick)) {
                                // A held landmark remains the same native key even if streaming
                                // changes its rail fraction before release.
                                request(if (hiddenTick) tick else gestureMap.targetAt(fraction(change.position.y)), flush = true)
                            }
                            if (!wasExpanded && inside) {
                                // Event timestamps describe the finger, whereas dispatch time can
                                // include a slow layout/frame and turn an ordinary tap into a hold.
                                val longPress = change.uptimeMillis - down.uptimeMillis >= viewConfiguration.longPressTimeoutMillis
                                if (dragged || longPress) {
                                    lastTarget = state.previewKey?.let { gestureMap.targetForKey(it) }
                                    request(lastTarget, flush = true)
                                } else state.expand()
                            }
                            completed = true
                            break
                        }
                    }
                } finally {
                    // Busy stays set through a completed drag's queued release flush.
                    if (!completed && lastTarget != null) request(null)
                    if (state.navigationToken === requests) {
                        state.previewKey = null
                        state.held = false
                        state.touch()
                    }
                    // Let go, the thumb travels from under the finger to the place the transcript came to rest at.
                    val left = state.dragTop
                    if (!left.isNaN()) settleScope.launch {
                        state.settleFrom = left
                        state.settle.snapTo(if (motion) 1f else 0f)
                        state.dragTop = Float.NaN
                        state.settle.animateTo(0f, PocketMotion.rebound())
                    }
                }
            }
        }) {
        val heightPx = with(density) { maxHeight.toPx() }
        val widthPx = with(density) { maxWidth.toPx() }
        val expansion = state.expansion.value.coerceIn(0f, 1f)
        val dark = colors.bg.luminance() < .3f
        val accent = if (dark) Color(0xFFD5AF76) else Color(0xFFA57E44)
        val activeThumb = state.held && state.expanded
        // Worked out where it is used (drawing, placing), from the viewport as it is then.
        fun thumbNow() = minimapThumb(viewportState.value, heightPx, insetPx, thumbHeightPx, fixed = true)
        val collapsedWidth = minOf(widthPx, with(density) { 24.dp.toPx() })
        val collapsedMarks = remember(map, heightPx, collapsedWidth, density) {
            minimapMarks(map, null, collapsedWidth, heightPx, density.density, expanded = false)
        }
        val collapsedByKey = remember(collapsedMarks) { collapsedMarks.groupBy { it.key } }
        val expandedByKey = remember(expandedMarks) { expandedMarks.groupBy { it.key } }
        // One mark, in its place and its ink. [stressed] is the row the transcript is at or the one under the finger.
        fun DrawScope.ink(mark: MinimapMark, opacity: Float, expanded: Boolean, stressed: Boolean, current: Boolean) {
            val inset = insetPx.coerceAtMost(size.height / 4f)
            val track = size.height - 2f * inset
            val alpha = if (preferences.highContrast) {
                if (current) 1f else .72f
            } else when {
                stressed -> .90f
                !expanded -> if (mark.kind == TranscriptKind.User) .38f else .16f
                mark.ink == MinimapInk.Question -> .82f
                mark.ink == MinimapInk.Added || mark.ink == MinimapInk.Removed -> .72f
                mark.ink == MinimapInk.Strong -> .56f
                mark.ink == MinimapInk.Faint -> .24f
                else -> .36f
            }
            val colour = if (!expanded || preferences.highContrast) colors.ink else when (mark.ink) {
                MinimapInk.Question -> accent
                MinimapInk.Added -> if (dark) Color(0xFF75C791) else Color(0xFF34834E)
                MinimapInk.Removed -> if (dark) Color(0xFFE58E8E) else Color(0xFFBB5757)
                else -> colors.ink
            }
            // The expanded geometry is worked out once at full width; the width animation only scales it.
            val widthScale = if (expanded) size.width / with(density) { 48.dp.toPx() } else 1f
            val left = mark.left * widthScale
            val length = if (!expanded && stressed) with(density) { 15.dp.toPx() } else mark.width * widthScale
            // Wholly open or wholly shut, every mark is where it was worked out to be; only between the two do the
            // question marks travel from equal Codex spacing to the length-weighted map, and only then is each
            // one's other place looked up. Replies fade in in place.
            val steady = expansion <= 0f || expansion >= 1f
            val questionFraction = if (steady) null else map.questionFraction(mark.key, 10f * density.density / track)
            val y = if (questionFraction != null) {
                val collapsedY = inset + questionFraction * track - mark.height / 2f
                val expandedY = if (expanded) mark.top else map.slot(mark.key)?.let { inset + map.tick(it).fraction * track - mark.height / 2f } ?: mark.top
                collapsedY + (expandedY - collapsedY) * expansion
            } else mark.top
            drawRoundRect(colour.copy(alpha = (alpha * opacity).coerceAtMost(1f)), Offset(left, y),
                Size(length.coerceAtMost(size.width - left), mark.height), CornerRadius(mark.height / 2f))
        }
        // The ink is drawn in two passes. Every mark as it always is goes into a layer of its own, recorded again
        // only when the conversation, the rail's size or its opening changes. The one or two that stand out (where
        // the transcript is, what the finger is on) are drawn over it, and they alone are drawn again as the thumb
        // moves. Measured 2026-12-13 on MuMu with 271 rows: recording every mark in every frame of a drag took 3 to
        // 4 ms of the 16 there are. Both passes are captured for the thumb's glass.
        Box(Modifier.fillMaxSize().layerBackdrop(inkBackdrop)) {
            Canvas(Modifier.fillMaxSize().graphicsLayer()) {
                if (expansion < 1f) for (mark in collapsedMarks) ink(mark, 1f - expansion, expanded = false, stressed = false, current = false)
                if (expansion > 0f) for (mark in expandedMarks) ink(mark, expansion, expanded = true, stressed = false, current = false)
            }
            Canvas(Modifier.fillMaxSize()) {
                val currentRow = viewportState.value?.let { map.targetAt(it.start)?.key }
                val inspected = state.previewKey
                fun stress(marks: Map<String, List<MinimapMark>>, opacity: Float, expanded: Boolean) {
                    if (opacity <= 0f) return
                    val current = if (expanded) currentRow else map.currentQuestion(currentRow)
                    current?.let(marks::get)?.forEach { ink(it, opacity, expanded, stressed = true, current = true) }
                    if (inspected != null && inspected != current)
                        marks[inspected]?.forEach { ink(it, opacity, expanded, stressed = true, current = false) }
                }
                stress(collapsedByKey, 1f - expansion, false)
                stress(expandedByKey, expansion, true)
            }
        }
        if (hasViewport && expansion > 0f) {
            val thumbInset = minOf(5.dp, maxWidth / 4)
            val thumbLength = with(density) { thumbHeightPx.coerceAtMost((heightPx - 2f * insetPx.coerceAtMost(heightPx / 4f)).coerceAtLeast(0f)).toDp() }
            MinimapGlassThumb(inkBackdrop, activeThumb, expansion,
                // Placed, not composed: carried, it is where the finger is; let go, it springs the rest of the way home.
                Modifier.offset {
                    val carried = state.dragTop
                    val home = thumbNow()?.top ?: 0f
                    val way = state.settle.value
                    val top = when {
                        !carried.isNaN() -> carried
                        way != 0f && !state.settleFrom.isNaN() -> home + (state.settleFrom - home) * way
                        else -> home
                    }
                    val trackInset = insetPx.coerceAtMost(heightPx / 4f)
                    IntOffset(thumbInset.roundToPx(), top.coerceIn(trackInset,
                        (heightPx - trackInset - thumbLength.toPx()).coerceAtLeast(trackInset)).roundToInt())
                }
                    .width(minOf(30.dp, (maxWidth - thumbInset * 2).coerceAtLeast(0.dp)))
                    .height(thumbLength).testTag("conversation-minimap-thumb"))
        }
    }
    MinimapPlaceName(state, map, backdrop)
    }
}

/**
 * The place under the finger, named beside the rail: the question it belongs to, what is next to it and how far
 * through the conversation it is.
 *
 * It is part of the page, not a window of its own. A popup is moved by the window manager, once for every frame the
 * finger moves, and each move held that frame up: measured 2026-12-13 on MuMu, the rail was redrawn 28 to 39 times
 * a second while its thumb was carried and no seek was made in between. Here it takes no room, is placed past the
 * rail's edge while placing (never while composing), and is composed again only when the place it names changes.
 * It lies outside the transcript's capture, so its glass samples the transcript and never itself.
 */
@Composable
private fun MinimapPlaceName(state: ConversationMinimapState, map: ConversationMinimapMap, backdrop: Backdrop?) {
    val named = state.previewKey?.let(map::preview)
    // What was named last stays drawn while it leaves.
    val kept = remember { arrayOfNulls<MinimapPreview>(1) }
    if (named != null) kept[0] = named
    val shown by animateFloatAsState(if (named != null) 1f else 0f,
        (if (named != null) PocketMotion.state<Float>() else PocketMotion.exit()).orSnap(rememberPocketMotion()), label = "minimap-place")
    val preview = named ?: kept[0]?.takeIf { shown > .01f } ?: return
    val gap = with(LocalDensity.current) { 8.dp.roundToPx() }
    val widest = (LocalConfiguration.current.screenWidthDp.dp - 48.dp - 24.dp).coerceAtLeast(96.dp)
    val origin = if (LocalLayoutDirection.current == LayoutDirection.Ltr) 0f else 1f
    Box(Modifier.layout { measurable, constraints ->
        val placeable = measurable.measure(Constraints(maxHeight = constraints.maxHeight))
        layout(constraints.maxWidth, constraints.maxHeight) {
            val y = (state.previewFraction * constraints.maxHeight).roundToInt() - placeable.height / 2
            placeable.placeRelative(constraints.maxWidth + gap, y.coerceIn(0, (constraints.maxHeight - placeable.height).coerceAtLeast(0)))
        }
    }.graphicsLayer {
        // It comes out of the rail's side and goes back into it.
        val way = shown.coerceIn(0f, 1.1f)
        alpha = way.coerceAtMost(1f)
        scaleX = .9f + .1f * way; scaleY = .9f + .1f * way
        transformOrigin = TransformOrigin(origin, .5f)
    }) {
        PocketGlassSurface(Modifier.width(minOf(240.dp, widest)).testTag("conversation-minimap-preview"),
            shape = RoundedCornerShape(12.dp), backdrop = backdrop, dense = true) {
            Column(Modifier.padding(horizontal = 12.dp, vertical = 8.dp)) {
                PText("提问：${preview.question}", style = Pocket.type.labelSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                PText("邻近：${preview.neighbor}", style = Pocket.type.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                PText(preview.position, style = Pocket.type.caption, color = Pocket.colors.inkMuted,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}
