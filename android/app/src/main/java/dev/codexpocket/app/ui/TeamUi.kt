package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.AnimationVector1D
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.boundsInParent
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.PI
import kotlin.math.min
import kotlin.math.sin

/** How a member stands, in a word. */
internal fun teamStatus(member: TeamMember): String = when (member.status) {
    "starting" -> "正在开始"
    "running" -> "进行中"
    "waiting" -> "等你确认"
    "failed" -> "没有启动"
    else -> "空闲"
}

/** Why a member could not be started or did not finish, where the computer said. */
internal fun teamFailure(member: TeamMember): String? = when (member.error) {
    null -> null
    "agent_not_installed" -> "电脑上未安装 ${member.agentName}"
    "agent_auth_required" -> "${member.agentName} 还没有登录，请先在电脑上登录"
    "agent_start_failed", "agent_adapter_missing" -> "${member.agentName} 没有启动起来"
    "runtime_offline", "runtime_unavailable" -> "${member.agentName} 在电脑上没有运行"
    "turn_failed" -> "上一轮没有完成"
    else -> "没能开始"
}

/** Who asked a member, as it is said beside its name: the lead, or another member. */
internal fun teamAsker(by: String): String = if (by == "lead") "主持叫的" else "$by 叫的"

/** How long something took, in the largest two units that say it. */
internal fun teamTook(millis: Long): String {
    val seconds = (millis / 1000).coerceAtLeast(0)
    return when {
        seconds < 60 -> "$seconds 秒"
        seconds < 3600 -> if (seconds % 60 == 0L) "${seconds / 60} 分" else "${seconds / 60} 分 ${seconds % 60} 秒"
        else -> "${seconds / 3600} 小时 ${seconds % 3600 / 60} 分"
    }
}

/** The colour a member's drop takes from the agent that plays it: the agent's own, or the app's accent. */
@Composable
internal fun teamTint(agent: String): Color = AgentLooks.accent(agent) ?: Pocket.colors.accent

/**
 * A member as a drop: the mark of the agent that plays it, in a body that is round at rest, never quite round while
 * the member works, draws breath while it waits for the reader, and is the colour of what went wrong when it failed.
 * [status] is a member's (`idle`, `starting`, `running`, `waiting`, `failed`).
 */
@Composable
internal fun TeamDrop(agent: String, status: String, modifier: Modifier = Modifier, size: Dp = 28.dp, ripple: Any? = null, seed: Int = 0, well: Color = Pocket.colors.fillStrong) {
    val c = Pocket.colors
    val tint = teamTint(agent)
    val working = status == "running" || status == "starting"
    PLiquidDrop(modifier, size, fill = when (status) {
        "waiting" -> c.warningSoft
        "failed" -> c.dangerSoft
        "running", "starting" -> tint.copy(alpha = .22f).compositeOver(well)
        else -> well
    }, halo = tint.copy(alpha = .16f), active = working, swell = status == "waiting", ripple = ripple, seed = seed) {
        PAgentMark(agent, Modifier.size(size * .56f), tint = if (status == "failed") c.onDangerSoft else Color.Unspecified, working = working)
    }
}

/** What a team is at, for where its conversation is listed: who waits for the reader, or who is at work; nothing when all of them rest. */
internal fun teamHomeState(room: TeamRoom): String? {
    val waiting = room.members.filter { it.status == "waiting" }
    val working = room.working
    return when {
        waiting.isNotEmpty() -> "${waiting.joinToString("、") { it.name }} 等你确认"
        working.isNotEmpty() -> "${working.joinToString("、") { it.name }} 在做"
        room.held.isNotEmpty() -> "${room.held.size} 个请求等你决定"
        else -> null
    }
}

/**
 * A conversation's team in the least room, where the conversation is listed: its members as drops that run into one
 * another, each with its agent's mark, at work while the member is. More than four are the first four.
 */
@Composable
internal fun TeamHomeMark(room: TeamRoom, modifier: Modifier = Modifier) {
    val c = Pocket.colors
    val shown = room.members.take(4)
    if (shown.isEmpty()) return
    val waiting = room.members.any { it.status == "waiting" }
    val names = room.members.joinToString("、") { it.name }
    PLiquidCluster(shown.size, modifier.semantics(mergeDescendants = true) { contentDescription = tr("小组：$names"); teamHomeState(room)?.let { stateDescription = tr(it) } },
        size = 20.dp, step = 13.dp, fill = if (waiting) c.warningSoft else c.fillStrong, active = { index -> shown[index].busy && shown[index].status != "waiting" }) { index ->
        PAgentMark(shown[index].agent, Modifier.size(11.dp), working = shown[index].busy && shown[index].status != "waiting")
    }
}

/** A droplet on its way between two of the dock's capsules; [from] null is the reader's words, rising from where they were written. */
private class TeamFlight(val from: String?, val to: String) { val progress: Animatable<Float, AnimationVector1D> = Animatable(0f) }

/** The name the dock keeps its own first drop under: where the team as a whole stands, and what the lead's asks leave from. */
private const val Pool = ""

/**
 * The conversation's team, above the composer, as one pool: a drop for the team itself, which opens it, and a
 * capsule for each member, led by the member's own drop. Members at work beside each other run together. What is
 * asked is seen to travel: the reader's words rise into the members they address, a member that asks another sends
 * a droplet across, and one that has finished sends one back to the pool. A tap on a member opens it.
 *
 * It takes no more room than it needs: with nothing under way the members' drops are drawn into the team's own and
 * the dock is one small capsule, which a tap opens out again. It opens by itself while anyone is at work or something
 * waits to be decided and folds a moment after, unless the reader opened it (then it stays until they fold it, at the
 * end of the row) or folded it while members worked (then it stays folded until they are done).
 */
@Composable
internal fun TeamDock(room: TeamRoom, chat: ChatEntity, modifier: Modifier = Modifier, onOpen: (TeamMember) -> Unit, onManage: () -> Unit) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val scope = rememberCoroutineScope()
    val arrivals = rememberPocketArrivals("team:${chat.key.encoded}")
    val places = remember { mutableStateMapOf<String, Rect>() }
    val flights = remember { mutableStateListOf<TeamFlight>() }
    val gulps = remember { mutableStateMapOf<String, Int>() }
    val busy = room.members.any { it.busy }
    val phase = rememberGlyphLoop(busy, LiquidPeriod)
    val names = listOf(Pool) + room.members.map { it.name }
    val working = listOf(busy) + room.members.map { it.status == "running" || it.status == "starting" }
    val joins = (0 until names.size - 1).map { index ->
        key(names[index], names[index + 1]) {
            animateFloatAsState(if (working[index] && working[index + 1] && motion) 1f else 0f, PocketMotion.morph<Float>().orSnap(motion), label = "team-join")
        }
    }
    val ground = c.fillStrong.copy(alpha = .75f).compositeOver(c.bg)
    // Open or folded: the reader's choice where they made one ("open", "shut"), else by whether there is anything to see.
    val live = busy || room.held.isNotEmpty()
    var choice by androidx.compose.runtime.saveable.rememberSaveable(chat.key.encoded) { mutableStateOf("") }
    // A team seated a moment ago is shown as it is before it is put away.
    val seated = room.members.map { it.name }
    val fresh = remember { System.currentTimeMillis() / 1000 - room.updatedAt in 0..8 }
    var auto by remember { mutableStateOf(live || fresh) }
    val first = remember { booleanArrayOf(true) }
    LaunchedEffect(live, seated) {
        val began = first[0]
        first[0] = false
        if (live) { auto = true; return@LaunchedEffect }
        // What the reader folded while members worked is theirs to fold only until the work is over.
        if (choice == "shut") choice = ""
        if (began && !fresh) return@LaunchedEffect
        auto = true
        pocketPause(if (began) 6_000 else 2_600)
        auto = false
    }
    val open = when (choice) { "open" -> true; "shut" -> false; else -> auto }
    val fold = animateFloatAsState(if (open) 0f else 1f, PocketMotion.fold<Float>().orSnap(motion), label = "team-dock-fold")
    val scroll = rememberScrollState()
    LaunchedEffect(open) { if (!open) { if (motion) scroll.animateScrollTo(0) else scroll.scrollTo(0) } }
    // What changed since the members were last told of sends something on its way.
    val before = remember { HashMap<String, TeamMember>() }
    LaunchedEffect(room.members) {
        val known = HashMap(before)
        before.clear(); room.members.forEach { before[it.name] = it }
        if (!motion || known.isEmpty()) return@LaunchedEffect
        room.members.forEach { now ->
            val was = known[now.name] ?: return@forEach
            val began = now.busy && (!was.busy || (now.asked != null && now.asked.id != was.asked?.id))
            val ended = was.busy && !now.busy && now.status != "failed"
            val flight = when {
                began -> TeamFlight(when (val by = now.asked?.by) { null, "user" -> null; "lead" -> Pool; else -> by.takeIf { it in places && it != now.name } ?: Pool }, now.name)
                ended -> TeamFlight(now.name, Pool)
                else -> return@forEach
            }
            // Folded by the reader, nothing has anywhere to fly to: the team's drop takes it in.
            if (choice == "shut") { gulps[Pool] = (gulps[Pool] ?: 0) + 1; return@forEach }
            flights += flight
            scope.launch {
                try { flight.progress.animateTo(1f, tween(if (flight.from == null) 460 else 640, easing = PocketMotion.EaseInOut)) }
                finally { flights -= flight }
                gulps[flight.to] = (gulps[flight.to] ?: 0) + 1
            }
        }
    }
    val path = remember { Path() }
    val half = with(androidx.compose.ui.platform.LocalDensity.current) { 17.dp.toPx() }
    val step = with(androidx.compose.ui.platform.LocalDensity.current) { 18.dp.toPx() }
    val lead = with(androidx.compose.ui.platform.LocalDensity.current) { 15.dp.toPx() }
    Box(modifier.fillMaxWidth()) {
    Row(Modifier.fillMaxWidth().horizontalScroll(scroll).testTag("team-strip").padding(horizontal = 16.dp).drawBehind {
        val r = 17.dp.toPx()
        val t = phase.value
        val folded = fold.value
        path.rewind()
        // Folded, the team's drop is drawn out into a capsule that holds the members' drops.
        places[Pool]?.takeIf { folded > 0f }?.let { pool ->
            Liquid.capsule(path, pool.left, pool.center.y - r, pool.right + folded * (room.members.size * step + 14.dp.toPx()), pool.center.y + r)
        }
        // Neighbours at work lean into each other: the neck between them swells and slackens as they go.
        for (index in 0 until names.size - 1) {
            val join = joins[index].value
            if (join <= 0f) continue
            val a = places[names[index]] ?: continue
            val b = places[names[index + 1]] ?: continue
            Liquid.bridge(path, Offset(a.right - r, a.center.y), r, Offset(b.left + r, b.center.y), r,
                spread = .5f * join * (1f - folded.coerceIn(0f, 1f)) * (.8f + .2f * sin(2.0 * PI * (t + index * .37f)).toFloat()), reach = 1.6f)
        }
        flights.forEach { flight ->
            val to = places[flight.to] ?: return@forEach
            val p = flight.progress.value
            val bead = 5.5.dp.toPx() * (.72f + .28f * sin(PI * p).toFloat())
            val end = Offset(to.center.x, to.center.y)
            val from = flight.from?.let { places[it] }
            // The reader's words come up from where they were written; anything else leaves the capsule it comes from, over the top.
            val start = from?.center ?: Offset(end.x, end.y + 34.dp.toPx())
            val lift = if (from == null) 0f else min(22.dp.toPx(), kotlin.math.abs(end.x - start.x) * .4f)
            val at = Offset(start.x + (end.x - start.x) * p, start.y + (end.y - start.y) * p - lift * sin(PI * p).toFloat())
            Liquid.circle(path, at, bead)
            // It is one with what it leaves until it has got away, and one with what it reaches before it is there.
            if (from != null) Liquid.bridge(path, Offset(at.x.coerceIn(from.left + r, from.right - r), from.center.y), r, at, bead, reach = 1.5f)
            Liquid.bridge(path, Offset(at.x.coerceIn(to.left + r, to.right - r), to.center.y), r, at, bead, reach = 1.5f)
        }
        if (!path.isEmpty) drawPath(path, ground)
    }, horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
        val taps = rememberPTaps()
        val at = room.working.size
        Box(Modifier.size(44.dp).onPlaced { places[Pool] = it.boundsInParent().let { box -> Rect(box.center.x - half, box.top, box.center.x + half, box.bottom) } }
            .clip(CircleShape).pocketPressable(role = Role.Button, pressedScale = .9f, highlight = false, onClick = taps.then(onManage)).testTag("team-manage")
            .semantics { contentDescription = tr("小组"); stateDescription = if (at > 0) tr("$at 位成员在做") else tr("都空闲") }, contentAlignment = Alignment.Center) {
            PLiquidDrop(Modifier.pocketBounce(gulps[Pool]), 34.dp, fill = ground, halo = c.accent.copy(alpha = .14f), active = busy, ripple = gulps[Pool]) {
                PTapIcon(PocketIcons.Users, taps.count, Modifier.size(16.dp), tint = if (busy) c.ink else c.inkMuted)
            }
        }
        room.members.forEachIndexed { index, member -> key(member.name) {
            TeamChip(member, ground, gulps[member.name], index, Modifier.pocketArrival(arrivals, member.name, origin = TransformOrigin(0f, 1f))
                .onPlaced { places[member.name] = it.boundsInParent() }, enabled = open, fold = { fold.value },
                // Where its drop stands in the folded capsule, from where it stands in the row.
                shift = { val pool = places[Pool]; val own = places[member.name]; if (pool == null || own == null) 0f else pool.right + lead + index * step - (own.left + half) }) { onOpen(member) }
        } }
        // Folding is asked for at the end of the row, where it is out of the way of the members.
        val shut = rememberPTaps()
        Box(Modifier.size(36.dp, 44.dp).graphicsLayer { alpha = 1f - fold.value.coerceIn(0f, 1f) }.clip(CircleShape)
            .pocketPressable(enabled = open, role = Role.Button, pressedScale = .86f, highlight = false, onClick = shut.then { choice = if (live) "shut" else ""; auto = false })
            .testTag("team-shut").semantics { contentDescription = tr("收起小组成员") }, contentAlignment = Alignment.Center) {
            PTapIcon(PocketIcons.ChevronLeft, shut.count, Modifier.size(16.dp), tint = c.inkFaint)
        }
    }
    // Folded, the whole capsule is one thing to tap, and opens the dock out.
    if (!open) Box(Modifier.padding(start = 16.dp).size(44.dp + 18.dp * room.members.size + 14.dp, 44.dp).clip(PocketRadii.capsule)
        .pocketPressable(role = Role.Button, pressedScale = .96f, highlight = false) { choice = "open" }
        .testTag("team-unfold").semantics { contentDescription = tr("展开小组成员"); teamHomeState(room)?.let { stateDescription = tr(it) } })
    }
}

@Composable
private fun TeamChip(member: TeamMember, ground: Color, gulp: Int?, seed: Int, modifier: Modifier = Modifier, enabled: Boolean = true, fold: () -> Float = { 0f },
    shift: () -> Float = { 0f }, onClick: () -> Unit) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val waiting = member.status == "waiting"
    val failed = member.status == "failed"
    val fill by animateColorAsState(when { waiting -> c.warningSoft; failed -> c.dangerSoft; else -> ground }, PocketMotion.color<Color>().orSnap(motion), label = "team-chip-fill")
    val ink by animateColorAsState(when { waiting -> c.warning; failed -> c.onDangerSoft; else -> c.ink }, PocketMotion.color<Color>().orSnap(motion), label = "team-chip-ink")
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(if (pressed) .94f else 1f, pocketPressSpring(), label = "team-chip")
    // A ring leaves the member's drop each time it finishes something.
    var done by remember { mutableIntStateOf(0) }
    val was = remember { booleanArrayOf(member.busy) }
    LaunchedEffect(member.busy) { if (was[0] && !member.busy) done++; was[0] = member.busy }
    val status = teamStatus(member)
    // The finger has a full row's height; the capsule that answers it is as tall as the composer's own.
    // Folded, the capsule and its words give way and the member's drop goes to its place beside the team's: it is moved, never laid out again.
    Box(modifier.graphicsLayer { translationX = shift() * fold() }.heightIn(min = 44.dp)
        .clickable(interactionSource = interaction, indication = null, enabled = enabled, role = Role.Button, onClick = onClick)
        .testTag("team-chip:${member.name}").semantics(mergeDescendants = true) { contentDescription = member.name; stateDescription = tr(status) },
        contentAlignment = Alignment.Center) {
        Row(Modifier.height(34.dp).pocketBounce(gulp, depth = .07f).graphicsLayer { scaleX = scale; scaleY = scale }.drawBehind {
            val shown = 1f - fold().coerceIn(0f, 1f)
            if (shown > 0f) drawRoundRect(fill.copy(alpha = fill.alpha * shown), cornerRadius = androidx.compose.ui.geometry.CornerRadius(size.height / 2f))
        }.padding(start = 4.dp, end = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
            TeamDrop(member.agent, member.status, size = 26.dp, ripple = done, seed = seed, well = if (c.dark) c.bg else c.surface)
            PText(member.name, Modifier.widthIn(max = 140.dp).graphicsLayer { alpha = 1f - fold().coerceIn(0f, 1f) }.clearAndSetSemantics { }, style = Pocket.type.label, color = ink, maxLines = 1,
                overflow = TextOverflow.Ellipsis, translate = false)
            PSwap(when { failed -> "failed"; member.waiting > 0 -> "queued:${member.waiting}"; else -> "" }, Modifier.graphicsLayer { alpha = 1f - fold().coerceIn(0f, 1f) }, contentAlignment = Alignment.Center,
                blur = 0.dp, scale = .5f, label = "team-chip-status") { shown ->
                when {
                    shown == "failed" -> PIcon(PocketIcons.ErrorOutline, null, Modifier.size(14.dp), tint = ink)
                    shown.startsWith("queued:") -> PText("+" + shown.removePrefix("queued:"), style = Pocket.type.caption, color = c.inkMuted, translate = false)
                    else -> Spacer(Modifier.size(0.dp))
                }
            }
        }
    }
}

/** A clock that counts up from [since] by the second, for something under way. It redraws itself and nothing else. */
@Composable
internal fun TeamElapsed(since: Long, modifier: Modifier = Modifier, color: Color = Pocket.colors.inkMuted) {
    var seconds by remember(since) { mutableLongStateOf(((System.currentTimeMillis() - since) / 1000).coerceAtLeast(0)) }
    LaunchedEffect(since) { while (true) { seconds = ((System.currentTimeMillis() - since) / 1000).coerceAtLeast(0); delay(1000) } }
    PText(elapsedLabel(seconds), modifier, style = Pocket.type.caption.copy(fontFeatureSettings = "tnum"), color = color, maxLines = 1, translate = false)
}

/** Whether a member's turn is shown in brief: the reader's choice where they made one, else only a turn under way beside others. */
internal fun teamFolded(block: TeamBlock, round: TeamRound?, expansions: Set<String>): Boolean = when {
    "team-shut:${block.key}" in expansions -> true
    "team-open:${block.key}" in expansions -> false
    else -> block.running && round != null
}

/** Turns a member's turn over between in brief and in full, through [toggle], which adds or removes one key. */
internal fun teamFold(block: TeamBlock, round: TeamRound?, expansions: Set<String>, toggle: (String) -> Unit) {
    val shut = "team-shut:${block.key}"; val open = "team-open:${block.key}"
    val usual = block.running && round != null
    if (teamFolded(block, round, expansions)) {
        if (shut in expansions) toggle(shut)
        if (usual && open !in expansions) toggle(open)
    } else {
        if (open in expansions) toggle(open)
        if (!usual && shut !in expansions) toggle(shut)
    }
}

/**
 * Where a round of several begins: the reader's words where they began it, then the members it went to as drops
 * that part from one, with how many are still at it. A tap folds the whole round away under this line and opens it again.
 */
@Composable
internal fun TeamRoundHead(round: TeamRound, lead: String, shut: Boolean, fresh: Boolean, timeline: NativeTimeline?, online: Boolean, onDetail: (TimelineItem) -> Unit,
    onFold: () -> Unit, onStop: () -> Unit, modifier: Modifier = Modifier) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val members = round.members
    val working = round.working
    val spread = remember(round.id) { Animatable(if (fresh && motion) 0f else 1f) }
    LaunchedEffect(round.id) { if (spread.value < 1f) { pocketPause(120); spread.animateTo(1f, PocketMotion.morph<Float>().orSnap(motion)) } }
    val names = members.joinToString("、") { it.name }
    Column(modifier.fillMaxWidth().testTag("team-round:${round.id}")) {
        round.said?.let { said -> Box(Modifier.padding(top = 16.dp)) {
            TranscriptRowView(said, round.blocks.first { it.leads }.thread.encoded, true, {}, onDetail, timeline = timeline, online = online)
        } }
        Row(Modifier.fillMaxWidth().padding(top = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.weight(1f).heightIn(min = 44.dp).clip(PocketRadii.control).pocketPressable(role = Role.Button, pressedScale = .985f, highlight = false, onClick = onFold)
                .testTag("team-round-fold:${round.id}").semantics(mergeDescendants = true) { stateDescription = tr(if (shut) "已收起" else "已展开") },
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                PLiquidCluster(members.size, size = 26.dp, step = 19.dp, spread = { spread.value }, fill = c.fillStrong,
                    active = { index -> members[index].name in working }) { index ->
                    PAgentMark(members[index].agent, Modifier.size(14.dp), working = members[index].name in working)
                }
                Column(Modifier.weight(1f)) {
                    PText(if (round.by == "lead") "$lead 派给 $names" else names, style = Pocket.type.labelSmall, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        translate = round.by == "lead")
                    PSwapText(when {
                        working.isEmpty() && shut -> round.elapsedMs?.let { "${members.size} 位成员 · 用时 ${teamTook(it)}" } ?: "${members.size} 位成员"
                        working.isEmpty() -> "${members.size} 位成员"
                        working.size == members.size -> "${members.size} 位都在做"
                        else -> "${working.size} 位在做，${members.size - working.size} 位做完了"
                    }, Modifier.testTag("team-round-state:${round.id}"), style = Pocket.type.caption, color = c.inkMuted)
                }
                val turn by animateFloatAsState(if (shut) -90f else 0f, PocketMotion.state<Float>().orSnap(motion), label = "team-round-turn")
                PIcon(PocketIcons.ExpandMore, null, Modifier.size(18.dp).graphicsLayer { rotationZ = turn }, tint = c.inkMuted)
            }
            if (working.isNotEmpty()) PIconButton(PocketIcons.StopCircle, "停止这一轮", onStop, Modifier.testTag("team-round-stop:${round.id}"), tint = c.inkMuted)
        }
    }
}

/**
 * One turn of a member, where it stands in the conversation: the reader's words if it stands alone and they were
 * for it, then who is speaking, then what it did and answered as its own conversation would show it. The member's
 * drop heads a line in the agent's colour that runs down its side, so whose a stretch of the conversation is is seen
 * without reading; while the member works something runs down that line. In brief ([teamFolded]) a turn under way
 * shows only what it is at now, and one that is over shows how its answer begins.
 */
@Composable
internal fun TeamBlockView(block: TeamBlock, timeline: NativeTimeline?, expansions: Set<String>, online: Boolean, onExpand: (String) -> Unit, onDetail: (TimelineItem) -> Unit,
    onMember: (TeamMember) -> Unit, modifier: Modifier = Modifier, round: TeamRound? = null, nested: Boolean = false, onStop: ((TeamMember) -> Unit)? = null,
    onOpen: ((TeamMember) -> Unit)? = null) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val scope = block.thread.encoded
    val tint = teamTint(block.member.agent)
    val shut = teamFolded(block, round, expansions)
    val waiting = block.running && block.member.status == "waiting"
    // While it works, a drop slides down its line and melts at the foot (`drawTeamRail`): it is seen to be at it
    // however little it says.
    val lit by animateFloatAsState(if (block.running && motion) 1f else 0f, PocketMotion.state<Float>().orSnap(motion), label = "team-rail")
    val signal = rememberRailSignal(block.running && !waiting && motion)
    val halt by animateFloatAsState(if (waiting) 1f else 0f, PocketMotion.state<Float>().orSnap(motion), label = "team-halt")
    val alert = c.warning
    var done by remember(block.key) { mutableIntStateOf(0) }
    val was = remember(block.key) { booleanArrayOf(block.running) }
    LaunchedEffect(block.running) { if (was[0] && !block.running) done++; was[0] = block.running }
    // Keyed by the answer itself: once a turn is read back whole, its last answer can change with no row added.
    val answer = if (block.review && !block.running) block.answer else null
    val verdict = remember(block.key, answer) { answer?.let(TeamVerdict::of) }
    val branch = remember { Path() }
    Column(modifier.fillMaxWidth().testTag(block.key)) {
        if (round == null && block.leads && block.said != null) Box(Modifier.padding(top = 16.dp)) {
            TranscriptRowView(block.said, scope, true, {}, onDetail, timeline = timeline, online = online)
        }
        Column(Modifier.fillMaxWidth().padding(top = 10.dp, start = if (nested) 18.dp else 0.dp).drawBehind {
            val x = 13.dp.toPx()
            val top = 32.dp.toPx()
            val bottom = size.height - 4.dp.toPx()
            if (nested) {
                // It was asked by the member above: its line branches off that one.
                val from = x - 18.dp.toPx()
                branch.rewind()
                branch.moveTo(from, -8.dp.toPx()); branch.cubicTo(from, 10.dp.toPx(), from, 18.dp.toPx(), 1.dp.toPx(), 18.dp.toPx())
                drawPath(branch, tint.copy(alpha = .4f), style = Stroke(2.dp.toPx(), cap = StrokeCap.Round))
            }
            // The member's drop heads its line: while it works a signal runs from the drop to the foot and back, and a
            // still ring stands round the drop while it waits for the reader.
            drawTeamRail(x, Offset(x, 18.dp.toPx()), 13.dp.toPx(), top, bottom, tint, alert, lit, halt, signal)
        }.testTag("team-rail:${block.member.name}")) {
            Row(Modifier.fillMaxWidth().heightIn(min = 36.dp), verticalAlignment = Alignment.CenterVertically) {
                Row(Modifier.weight(1f).heightIn(min = 36.dp).clip(PocketRadii.control).pocketPressable(role = Role.Button, pressedScale = .98f, highlight = false) { onMember(block.member) }
                    .testTag("team-speaker:${block.member.name}").semantics(mergeDescendants = true) { stateDescription = tr(if (block.running) "进行中" else "已完成") },
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TeamDrop(block.member.agent, when { waiting -> "waiting"; block.running -> "running"; block.failed -> "failed"; else -> "idle" }, size = 26.dp, ripple = done)
                    PText(block.member.name, style = Pocket.type.label, maxLines = 1, translate = false)
                    PText(block.member.agentName, Modifier.weight(1f, fill = false), style = Pocket.type.caption, color = c.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
                    // Who asked is said where the round begins; here only where it was someone else along the way.
                    block.askedBy?.takeUnless { round != null && it == round.by }?.let { PBadge(teamAsker(it), dense = true) }
                }
                when {
                    block.running && block.member.startedAt != null -> TeamElapsed(block.member.startedAt, Modifier.padding(horizontal = 4.dp))
                    // Read in full, a turn with steps says how long it took where its steps are folded: it is not said twice.
                    !block.running && block.elapsedMs != null && (shut || block.rows.none { it.kind == TranscriptKind.Process }) ->
                        PText(teamTook(block.elapsedMs), Modifier.padding(horizontal = 4.dp), style = Pocket.type.caption, color = c.inkFaint, maxLines = 1)
                }
                // The member's own conversation, whole and apart from this one, is a tap away.
                if (onOpen != null && block.member.begun) Box(Modifier.size(40.dp).clip(CircleShape).pocketPressable(role = Role.Button, pressedScale = .88f, highlight = false) { onOpen(block.member) }
                    .testTag("team-open:${block.member.name}").semantics { contentDescription = tr("打开 ${block.member.name} 的对话") }, contentAlignment = Alignment.Center) {
                    PIcon(PocketIcons.ChatBubbleOutline, null, Modifier.size(16.dp), tint = c.inkFaint)
                }
                val turn by animateFloatAsState(if (shut) -90f else 0f, PocketMotion.state<Float>().orSnap(motion), label = "team-block-turn")
                Box(Modifier.size(40.dp).clip(CircleShape).pocketPressable(role = Role.Button, pressedScale = .88f, highlight = false) { teamFold(block, round, expansions, onExpand) }
                    .testTag("team-fold:${block.member.name}").semantics { contentDescription = tr(if (shut) "展开" else "收起") }, contentAlignment = Alignment.Center) {
                    PIcon(PocketIcons.ExpandMore, null, Modifier.size(18.dp).graphicsLayer { rotationZ = turn }, tint = c.inkFaint)
                }
            }
            // A review says what it is of while it is under way, and what it came to once it is over, ahead of what it found.
            if (block.review) Row(Modifier.fillMaxWidth().padding(start = 26.dp, top = 2.dp, bottom = 4.dp).testTag("team-review:${block.member.name}"), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                val of = block.ask?.of.orEmpty().filter { it != "lead" }
                PSwap(verdict, contentAlignment = Alignment.CenterStart, blur = 0.dp, scale = .8f, label = "team-verdict") { said ->
                    if (said == null) PBadge(if (block.running) "正在评审" else "评审", tone = PTone.Accent, leading = PocketIcons.Checklist, dense = true)
                    else PBadge(when { said.pass == true && said.findings == 0 -> "通过"; said.pass == true -> "通过，${said.findings} 条意见"; said.findings > 0 -> "要改 ${said.findings} 处"; else -> "要改" },
                        Modifier.testTag("team-verdict:${block.member.name}"), tone = if (said.pass == true) PTone.Positive else PTone.Warning,
                        leading = if (said.pass == true) PocketIcons.Check else PocketIcons.ErrorOutline, dense = true)
                }
                PText(if (of.isEmpty()) "大家的改动" else "${of.joinToString("、")} 的改动", Modifier.weight(1f), style = Pocket.type.caption, color = c.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            val rows = @Composable { shown: List<TranscriptRow> ->
                Column(Modifier.fillMaxWidth().padding(start = 26.dp)) {
                    shown.forEach { row -> key(row.key) {
                        Box(Modifier.fillMaxWidth().padding(top = if (row.kind == TranscriptKind.Answer) 8.dp else 2.dp).testTag("team-row:${row.key}")) {
                            TranscriptRowView(row, scope, row.kind == TranscriptKind.User || row.key in expansions, { onExpand(row.key) }, onDetail,
                                activityExpansions = expansions, onActivityExpansion = onExpand, timeline = timeline, online = online)
                        }
                    } }
                }
            }
            // What streams is not put in something that animates its size: a turn under way is laid out as it comes.
            if (block.running) rows(if (shut) block.rows.takeLast(1) else block.rows)
            else {
                PExpand(!shut) { rows(block.rows) }
                PExpand(shut && block.answer.isNotBlank()) {
                    val brief = remember(block.answer) { markdownPreview(block.answer) }
                    PText(brief, Modifier.fillMaxWidth().padding(start = 26.dp, top = 2.dp, bottom = 2.dp).testTag("team-brief:${block.member.name}"), style = Pocket.type.bodySmall,
                        color = c.inkMuted, maxLines = 2, overflow = TextOverflow.Ellipsis, translate = false)
                }
            }
            // Over, with nothing answered: stopped, or failed. Said, so that the block is not a name with nothing under it.
            if (block.unanswered) Row(Modifier.padding(start = 26.dp, top = 6.dp, bottom = 2.dp).testTag("team-ended:${block.member.name}"), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                val failed = block.status == "failed"
                PIcon(if (failed) PocketIcons.ErrorOutline else PocketIcons.StopCircle, null, Modifier.size(14.dp), tint = if (failed) c.danger else c.inkMuted)
                PText(if (failed) "没有完成" else "已停止", style = Pocket.type.bodySmall, color = if (failed) c.danger else c.inkMuted)
            }
            // What it is at now, folded or not, and whether that has gone quiet for too long.
            if (block.running) TeamWorkingLine(block, waiting, onStop?.let { stop -> { stop(block.member) } })
        }
    }
}

/** How long a member's step may go on saying nothing new before it is said to have stalled. */
internal const val TeamStall = 3 * 60_000L

/** What a member at work is at, in a few words, from the last thing its turn shows: [doing] is that thing's own line where it is a step under way. */
internal fun teamDoing(row: TranscriptRow?, waiting: Boolean, doing: () -> String): String {
    val item = row?.items?.lastOrNull()
    return when {
        waiting -> "等你确认"
        item == null -> "正在工作"
        row.kind == TranscriptKind.Answer -> "正在回答"
        item.type == "reasoning" -> "正在思考"
        item.type == "agentMessage" -> "正在说明"
        item.complete -> "正在想下一步"
        else -> doing().ifBlank { "正在工作" }
    }
}

/**
 * What a member at work is at now, in one line under its turn: the step under way as that step's own row says it
 * ("正在调用 browser_evaluate", "正在编辑 index.html"), thinking, answering, or simply at work, and how long that step
 * has gone on. A step that has said nothing new for [TeamStall] is said to have stalled, with a way to stop the member.
 */
@Composable
internal fun TeamWorkingLine(block: TeamBlock, waiting: Boolean, onStop: (() -> Unit)?, modifier: Modifier = Modifier) {
    val c = Pocket.colors
    val row = block.rows.lastOrNull()
    val item = row?.items?.lastOrNull()
    // When what it shows last changed, as this phone saw it; a step its agent timed says itself when it began.
    val stamp = item?.let { listOf(it.key, it.text.length, it.complete, it.status) }
    var changed by remember(block.key) { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(block.key, stamp) { changed = System.currentTimeMillis() }
    val timed = item?.takeUnless { it.complete }?.raw?.get("startedAtMs")?.let { (it as? kotlinx.serialization.json.JsonPrimitive)?.content?.toLongOrNull() }
    val began = timed?.takeIf { it in 1..changed } ?: changed
    var clock by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(block.key) { while (true) { clock = System.currentTimeMillis(); delay(1000) } }
    val quiet = (clock - began).coerceAtLeast(0)
    val stalled = !waiting && quiet >= TeamStall
    val step = if (item != null && !item.complete && row.kind != TranscriptKind.Answer && item.type !in setOf("reasoning", "agentMessage")) activityLine(item) else ""
    val doing = teamDoing(row, waiting) { step }
    Column(modifier.fillMaxWidth().padding(start = 26.dp, top = 6.dp, bottom = 2.dp).testTag("team-working:${block.member.name}")
        .semantics(mergeDescendants = true) { stateDescription = tr(if (stalled) "可能卡住了" else doing) }, verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            when {
                waiting -> PText(doing, style = Pocket.type.bodySmall, color = c.warning, maxLines = 1)
                stalled -> {
                    PIcon(PocketIcons.ErrorOutline, null, Modifier.size(14.dp), tint = c.warning)
                    PText(doing, Modifier.weight(1f, fill = false), style = Pocket.type.bodySmall, color = c.warning, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = step.isEmpty())
                }
                else -> ShimmerText(doing, Pocket.type.bodySmall, Modifier.weight(1f, fill = false))
            }
            if (!waiting && quiet >= 10_000) PText(teamTook(quiet), style = Pocket.type.caption.copy(fontFeatureSettings = "tnum"), color = if (stalled) c.warning else c.inkFaint, maxLines = 1)
        }
        if (stalled) Row(Modifier.testTag("team-stalled:${block.member.name}"), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            PText(tr("${teamTook(quiet)}没有新动静，可能卡住了"), Modifier.weight(1f, fill = false), style = Pocket.type.caption, color = c.inkMuted, maxLines = 2, overflow = TextOverflow.Ellipsis,
                translate = false)
            if (onStop != null) PTextAction("停止", onStop, Modifier.testTag("team-stalled-stop:${block.member.name}"), tint = c.danger, leading = PocketIcons.StopCircle)
        }
    }
}

/** What a review is asked for in, as the reader would say it: of the members named, or of everyone's work. */
internal fun teamReviewWords(of: List<String>): String = if (of.isEmpty()) tr("审一下大家最近的改动") else tr("审一下 ${of.joinToString("、")} 的改动")

/**
 * What can be done next where [round] has ended and nothing has been said since: try again what did not finish, have
 * whoever is there to review look at what was done, have the members a review found fault with put it right, and
 * have the lead sum up what several did.
 */
internal fun teamNext(s: PocketState, room: TeamRoom, round: TeamRound, lead: String, repo: PocketRepository): List<TeamNext> = buildList {
    val names = round.members.map { it.name }
    if (s.teamOps && !s.teamPending) {
        round.failed.forEach { name -> add(TeamNext(tr("重试 $name"), PocketIcons.Refresh, "team-next-again:$name", translate = false) { repo.teamAgain(name) }) }
        if (round.review) {
            // A review that found something to fix: whose work it was is asked to put it right. They are told what the review said.
            val verdict = round.blocks.lastOrNull { it.review }?.let { TeamVerdict.of(it.answer) }
            val reviewed = round.blocks.firstOrNull()?.ask?.of.orEmpty().filter { name -> room.member(name) != null }
            if (verdict != null && (verdict.pass != true || verdict.findings > 0)) reviewed.forEach { name ->
                add(TeamNext(tr("让 $name 按意见改"), PocketIcons.Wrench, "team-next-fix:$name", translate = false) { repo.teamAsk(listOf(name), tr("按 ${names.joinToString("、")} 的评审意见修改")) })
            }
        } else if (round.failed.size < names.size) room.reviewers(names).firstOrNull()?.let { reviewer ->
            add(TeamNext(tr("让 ${reviewer.name} 审一下"), PocketIcons.Checklist, "team-next-review", translate = false) { repo.teamAsk(listOf(reviewer.name), teamReviewWords(names), "review", names) })
        }
    }
    // The lead was not there for what the reader gave the members directly: it sums up when asked, which is the reader's to send.
    // A computer that has the lead sum up by itself does so once they are done.
    if (round.shared && round.by != "lead" && !(s.teamProposals && room.rules.conclude)) add(TeamNext(tr("让 $lead 汇总"), PocketIcons.AutoAwesome, "team-next-sum", translate = false) {
        repo.editDraft(tr("汇总一下 ${names.joinToString("、")} 刚才做的：结果怎样，还差什么。"))
    })
}

/** Something the reader can have done next where a round has come to its end. */
internal class TeamNext(val label: String, val icon: androidx.compose.ui.graphics.vector.ImageVector, val tag: String, val translate: Boolean = true, val action: () -> Unit)

/**
 * Where a round ends: the members' drops run together into one, with how it went and how long it took; and, while
 * nothing has been said since, what can be done next ([next]): have the lead sum up, have someone review, try
 * again what did not finish. A round of one says nothing here but what can be done next.
 */
@Composable
internal fun TeamRoundTail(round: TeamRound, fresh: Boolean, next: List<TeamNext>, modifier: Modifier = Modifier) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val members = round.members
    val failed = round.failed
    Column(modifier.fillMaxWidth().testTag("team-round-end:${round.id}")) {
        if (round.shared) {
            val spread = remember(round.id) { Animatable(if (fresh && motion) 1f else 0f) }
            val landed = remember(round.id) { Animatable(if (fresh && motion) 0f else 1f) }
            LaunchedEffect(round.id) {
                if (spread.value > 0f) {
                    pocketPause(160)
                    spread.animateTo(0f, PocketSprings.of<Float>(.62f, .78f).orSnap(motion))
                    landed.animateTo(1f, PocketSprings.bouncy<Float>(.4f).orSnap(motion))
                }
            }
            Row(Modifier.fillMaxWidth().padding(top = 10.dp).heightIn(min = 36.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Box(contentAlignment = Alignment.CenterStart) {
                    PLiquidCluster(members.size, size = 26.dp, step = 19.dp, spread = { spread.value },
                        fill = if (failed.isEmpty()) c.positiveSoft else c.warningSoft) { index ->
                        if (index == 0) PIcon(if (failed.isEmpty()) PocketIcons.Check else PocketIcons.ErrorOutline, null, Modifier.size(15.dp).graphicsLayer {
                            alpha = landed.value.coerceIn(0f, 1f); scaleX = .4f + .6f * landed.value; scaleY = scaleX
                        }, tint = if (failed.isEmpty()) c.positive else c.warning)
                    }
                }
                // Two phrases side by side, each of which reads by itself in another language.
                val went = when {
                    failed.isEmpty() -> "${members.size} 位都做完了"
                    failed.size == members.size -> "都没有做完"
                    else -> "${failed.joinToString("、")} 没有做完"
                }
                PText(round.elapsedMs?.let { "$went · 用时 ${teamTook(it)}" } ?: went, Modifier.weight(1f)
                    // The room the drops stood in is not given up (nothing is laid out again): the words move up to the one drop instead.
                    .graphicsLayer { translationX = -(members.size - 1) * 19.dp.toPx() * (1f - spread.value.coerceIn(0f, 1f)) }.testTag("team-round-result:${round.id}"), style = Pocket.type.caption, color = c.inkMuted, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
        }
        if (next.isNotEmpty()) Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(top = if (round.shared) 4.dp else 10.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            val entrance = rememberPocketEntrance(round.id)
            next.forEachIndexed { index, step -> key(step.tag) {
                val taps = rememberPTaps()
                Row(Modifier.pocketEntrance(entrance, index).heightIn(min = 44.dp).clip(PocketRadii.capsule).pocketPressable(role = Role.Button, pressedScale = .95f, onClick = taps.then(step.action))
                    .testTag(step.tag).padding(vertical = 5.dp), verticalAlignment = Alignment.CenterVertically) {
                    Row(Modifier.height(34.dp).clip(PocketRadii.capsule).background(c.fill).padding(start = 10.dp, end = 13.dp), verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        PTapIcon(step.icon, taps.count, Modifier.size(15.dp), tint = c.inkMuted)
                        PText(step.label, style = Pocket.type.labelSmall, maxLines = 1, translate = step.translate)
                    }
                }
            } }
        }
    }
}

/**
 * Where the members a team's lead started hand back to it: their drops run into the lead's, and the lead goes on
 * from what they said. Pocket begins that turn of the lead's; nobody wrote anything, so there is no message to show.
 */
@Composable
internal fun TeamConcludeMark(room: TeamRoom?, lead: String, leadAgent: String, fresh: Boolean, modifier: Modifier = Modifier) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val count = (room?.members?.size ?: 1).coerceIn(1, 4)
    val spread = remember { Animatable(if (fresh && motion) 1f else 0f) }
    LaunchedEffect(Unit) { if (spread.value > 0f) { pocketPause(140); spread.animateTo(0f, PocketSprings.of<Float>(.62f, .78f).orSnap(motion)) } }
    Row(modifier.fillMaxWidth().padding(top = 14.dp).heightIn(min = 36.dp).testTag("team-conclude").semantics(mergeDescendants = true) { },
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        PLiquidCluster(count + 1, size = 26.dp, step = 19.dp, spread = { spread.value }, fill = c.fillStrong) { index ->
            if (index == 0) PAgentMark(leadAgent, Modifier.size(14.dp)) else room?.members?.getOrNull(index - 1)?.let { PAgentMark(it.agent, Modifier.size(14.dp)) }
        }
        PText("成员做完了，交回给 $lead 汇总", Modifier.weight(1f).graphicsLayer { translationX = -count * 19.dp.toPx() * (1f - spread.value.coerceIn(0f, 1f)) }, style = Pocket.type.caption, color = c.inkMuted, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
}

/**
 * What the reader just said to members, on its way to them: the words where a message of theirs stands, and under
 * them one drop that parts into the members they are for. Where none of them could be started it says so and stays,
 * to be said again or taken back to the composer.
 */
@Composable
internal fun TeamSendingView(outgoing: TeamOutgoing, room: TeamRoom?, modifier: Modifier = Modifier, onRetry: () -> Unit = {}, onForget: () -> Unit = {}) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val names = outgoing.members.joinToString("、")
    val members = remember(outgoing.members, room) { outgoing.members.mapNotNull { room?.member(it) } }
    Column(modifier.fillMaxWidth().padding(top = 16.dp).testTag("team-sending:${outgoing.id}"), horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        PSurface(Modifier.widthIn(max = 560.dp).pocketBubblePop(TransformOrigin(1f, 1f)), shape = RoundedCornerShape(22.dp), color = c.fillStrong) {
            PText(outgoing.text, Modifier.padding(horizontal = 16.dp, vertical = 11.dp), style = Pocket.type.body, translate = false)
        }
        PSwap(outgoing.failed, contentAlignment = Alignment.CenterEnd, blur = 0.dp, label = "team-sending") { failed ->
            if (failed) Row(Modifier.testTag("team-sending-failed:${outgoing.id}"), verticalAlignment = Alignment.CenterVertically) {
                PIcon(PocketIcons.ErrorOutline, null, Modifier.size(14.dp), tint = c.danger)
                PText("没有叫到 $names", Modifier.padding(start = 6.dp), style = Pocket.type.caption, color = c.danger)
                PTextAction("重试", onRetry, Modifier.testTag("team-sending-retry:${outgoing.id}"), leading = PocketIcons.Refresh)
                PIconButton(PocketIcons.Close, "收回这条消息", onForget, Modifier.testTag("team-sending-forget:${outgoing.id}"), tint = c.inkMuted)
            } else Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PText("正在叫 $names", style = Pocket.type.caption, color = c.inkMuted)
                // One drop leaves the message and parts into the members it is for, gathered at the end nearest the words.
                val spread = remember(outgoing.id) { Animatable(if (motion) 0f else 1f) }
                LaunchedEffect(outgoing.id) { if (spread.value < 1f) { pocketPause(140); spread.animateTo(1f, PocketMotion.morph<Float>().orSnap(motion)) } }
                if (members.isNotEmpty()) PLiquidCluster(members.size, size = 24.dp, step = 18.dp, spread = { spread.value }, anchor = 1f, fill = c.fillStrong, active = { true }) { index ->
                    PAgentMark(members[index].agent, Modifier.size(13.dp), working = true)
                }
            }
        }
    }
}
