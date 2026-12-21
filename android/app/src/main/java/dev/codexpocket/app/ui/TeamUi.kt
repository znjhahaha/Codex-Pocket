package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*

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

/**
 * The members of the conversation's team, above the composer: one capsule each, led by the mark of the agent that
 * plays it, which is at work while the member is. A tap opens what there is to say of the member; the last capsule
 * opens the team itself.
 */
@Composable
internal fun TeamStrip(room: TeamRoom, chat: ChatEntity, modifier: Modifier = Modifier, onOpen: (TeamMember) -> Unit, onManage: () -> Unit) {
    val arrivals = rememberPocketArrivals("team:${chat.key.encoded}")
    Row(modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).testTag("team-strip").padding(horizontal = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        room.members.forEach { member -> key(member.name) {
            TeamChip(member, Modifier.pocketArrival(arrivals, member.name, origin = TransformOrigin(0f, 1f))) { onOpen(member) }
        } }
        val taps = rememberPTaps()
        Box(Modifier.size(44.dp).clip(CircleShape).pocketPressable(role = Role.Button, pressedScale = .9f, onClick = taps.then(onManage)).testTag("team-manage")
            .semantics { contentDescription = tr("小组成员") }, contentAlignment = Alignment.Center) {
            Box(Modifier.size(34.dp).clip(CircleShape).background(Pocket.colors.fillStrong.copy(alpha = .75f)), contentAlignment = Alignment.Center) {
                PTapIcon(PocketIcons.Users, taps.count, Modifier.size(16.dp), tint = Pocket.colors.inkMuted)
            }
        }
    }
}

@Composable
private fun TeamChip(member: TeamMember, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val waiting = member.status == "waiting"
    val failed = member.status == "failed"
    val fill by animateColorAsState(when { waiting -> c.warningSoft; failed -> c.dangerSoft; else -> c.fillStrong.copy(alpha = .75f) },
        PocketMotion.color<Color>().orSnap(motion), label = "team-chip-fill")
    val ink by animateColorAsState(when { waiting -> c.warning; failed -> c.onDangerSoft; else -> c.ink },
        PocketMotion.color<Color>().orSnap(motion), label = "team-chip-ink")
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(if (pressed) .94f else 1f, pocketPressSpring(), label = "team-chip")
    val status = teamStatus(member)
    // The finger has a full row's height; the capsule that answers it is as tall as the composer's own.
    Box(modifier.heightIn(min = 44.dp).clickable(interactionSource = interaction, indication = null, role = Role.Button, onClick = onClick)
        .testTag("team-chip:${member.name}").semantics(mergeDescendants = true) { contentDescription = member.name; stateDescription = tr(status) },
        contentAlignment = Alignment.Center) {
        Row(Modifier.height(34.dp).graphicsLayer { scaleX = scale; scaleY = scale }.clip(PocketRadii.capsule).background(fill)
            .padding(start = 9.dp, end = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            PAgentMark(member.agent, Modifier.size(16.dp), tint = if (failed) ink else Color.Unspecified, working = member.busy && !waiting)
            PText(member.name, Modifier.widthIn(max = 140.dp).clearAndSetSemantics { }, style = Pocket.type.label, color = ink, maxLines = 1,
                overflow = TextOverflow.Ellipsis, translate = false)
            PSwap(when { waiting -> "waiting"; failed -> "failed"; member.waiting > 0 -> "queued:${member.waiting}"; else -> "" }, contentAlignment = Alignment.Center,
                blur = 0.dp, scale = .5f, label = "team-chip-status") { shown ->
                when {
                    shown == "waiting" -> Box(Modifier.size(7.dp).background(c.warning, CircleShape))
                    shown == "failed" -> PIcon(PocketIcons.ErrorOutline, null, Modifier.size(14.dp), tint = ink)
                    shown.startsWith("queued:") -> PText("+" + shown.removePrefix("queued:"), style = Pocket.type.caption, color = c.inkMuted, translate = false)
                    else -> Spacer(Modifier.size(0.dp))
                }
            }
        }
    }
}

/**
 * What there is to say of one member: the agent that plays it, how it stands, and its part. From here it is addressed
 * (its name goes into the message being written), stopped, or read alone in its own conversation.
 */
@Composable
internal fun TeamMemberSheet(member: TeamMember, onDismiss: () -> Unit, onMention: () -> Unit, onStop: () -> Unit, onOpen: () -> Unit) {
    val c = Pocket.colors
    PSheet(member.name, onDismiss, maxHeightFraction = .7f) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).testTag("team-member").padding(horizontal = 20.dp).padding(bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                PAgentWell(member.agent, selected = true, size = 44.dp, working = member.busy && member.status != "waiting")
                Column(Modifier.weight(1f)) {
                    PText(member.agentName, style = Pocket.type.body, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
                    PSwapText(teamStatus(member), Modifier.testTag("team-member-status"), style = Pocket.type.caption,
                        color = when (member.status) { "waiting" -> c.warning; "failed" -> c.danger; "idle" -> c.inkMuted; else -> c.positive })
                }
                if (member.waiting > 0) PBadge("还有 ${member.waiting} 件在等", dense = true)
            }
            teamFailure(member)?.let { PText(it, Modifier.fillMaxWidth().testTag("team-member-failure"), style = Pocket.type.bodySmall, color = c.danger) }
            if (member.status == "waiting") PText("${member.name} 在等你确认一步操作。", style = Pocket.type.bodySmall, color = c.warning)
            if (member.brief.isNotBlank()) Column(Modifier.fillMaxWidth().clip(PocketRadii.control).background(c.sunken).padding(horizontal = 12.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp)) {
                PText("分工", style = Pocket.type.labelSmall, color = c.inkMuted)
                PText(member.brief, Modifier.testTag("team-member-brief"), style = Pocket.type.bodySmall, translate = false)
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                if (member.busy) PButton("停止", { onStop(); onDismiss() }, Modifier.weight(1f).testTag("team-member-stop"), kind = PButtonKind.Secondary, leading = PocketIcons.StopCircle)
                PButton("叫 ${member.name}", { onMention(); onDismiss() }, Modifier.weight(1f).testTag("team-member-mention"), leading = PocketIcons.AlternateEmail)
            }
            PTextAction("单独打开 ${member.name} 的对话", { onOpen(); onDismiss() }, Modifier.align(Alignment.CenterHorizontally).testTag("team-member-open"),
                enabled = member.begun, leading = PocketIcons.ArrowForward)
        }
    }
}

/**
 * The conversation's team: who is in it and what each one's part is. Members are added from the parts a team often
 * has or named freely, each played by an agent this computer can run; a team worth having again is kept on the
 * computer. Nothing is begun by seating someone: a member starts the first time it is addressed.
 */
@Composable
internal fun TeamSheet(s: PocketState, onDismiss: () -> Unit, onSave: (List<TeamRole>) -> Unit, onKeep: (String, List<TeamRole>, String?) -> Unit, onForget: (String) -> Unit) {
    val c = Pocket.colors
    val chat = s.selected ?: return
    val room = s.teamFor(chat)
    val agents = remember(s.agents) { s.collabAgents() }
    val seated = remember(room?.id, room?.members) { room?.members.orEmpty().map { it.role } }
    var members by remember(room?.id) { mutableStateOf(seated) }
    // -1 is a member being added; any other is the one being changed.
    var editing by rememberSaveable { mutableStateOf<Int?>(null) }
    var keeping by rememberSaveable { mutableStateOf(false) }
    val lead = s.agentMark(chat) ?: "Codex"
    PSheet("小组", onDismiss, subtitle = if (editing == null) "在这条对话里用 @ 叫成员干活；不带 @ 的话还是说给 $lead" else null, maxHeightFraction = .9f) {
        val at = editing
        if (at != null) TeamRoleEditor(members.getOrNull(at), members.filterIndexed { index, _ -> index != at }.map { it.name }, agents, s,
            onCancel = { editing = null }) { role ->
            members = if (at in members.indices) members.mapIndexed { index, old -> if (index == at) role else old } else members + role
            editing = null
        } else Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).testTag("team-sheet").padding(horizontal = 16.dp).padding(bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Column(Modifier.fillMaxWidth().pocketResize(), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                members.forEachIndexed { index, role -> key(role.name) {
                    Row(Modifier.fillMaxWidth().heightIn(min = 60.dp).clip(PocketRadii.control).pocketPressable(role = Role.Button, pressedScale = .985f) { editing = index }
                        .testTag("team-role:${role.name}").padding(start = 10.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        PAgentWell(role.agent, selected = false)
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                            PText(role.name, style = Pocket.type.body, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
                            PText(listOf(agents.firstOrNull { it.first == role.agent }?.second ?: agentDisplayName(role.agent), role.brief.lineSequence().firstOrNull().orEmpty())
                                .filter(String::isNotBlank).joinToString(" · "), style = Pocket.type.caption, color = c.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
                        }
                        PIconButton(PocketIcons.Close, "移出 ${role.name}", { members = members.filterIndexed { other, _ -> other != index } }, Modifier.testTag("team-role-remove:${role.name}"),
                            tint = c.inkMuted)
                    }
                } }
            }
            if (members.size < 8) PRow("添加成员", { editing = -1 }, Modifier.testTag("team-add"), icon = PocketIcons.Add,
                subtitle = if (members.isEmpty()) "比如前端、后端、测试，各由一个 Agent 来做" else null)
            // Teams kept on the computer: one of this project first, then the rest.
            val kept = remember(s.teamTemplates, chat.cwd) { s.teamTemplates.sortedByDescending { it.cwd != null && homeFolder(it.cwd) == homeFolder(chat.cwd) } }
            if (kept.isNotEmpty()) Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                PText("常用小组", Modifier.padding(horizontal = 4.dp, vertical = 4.dp).semantics { heading() }, style = Pocket.type.labelSmall, color = c.inkMuted)
                kept.forEach { template -> key(template.id) {
                    PRow(template.name, { members = template.roles }, Modifier.testTag("team-template:${template.id}"), icon = PocketIcons.Users,
                        subtitle = template.roles.joinToString("、") { it.name }, translate = false,
                        trailing = { PIconButton(PocketIcons.DeleteOutline, "删除常用小组 ${template.name}", { onForget(template.id) }, tint = c.inkMuted) })
                } }
            }
            PExpand(keeping) {
                var name by rememberSaveable { mutableStateOf("") }
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    PTextField(name, { name = it.take(40) }, Modifier.weight(1f).testTag("team-keep-name"), placeholder = "给这个小组起个名字", singleLine = true)
                    PButton("存下", { onKeep(name, members, chat.cwd.takeIf(String::isNotBlank)); keeping = false; name = "" }, Modifier.testTag("team-keep-save"),
                        kind = PButtonKind.Secondary, enabled = name.isNotBlank() && members.isNotEmpty())
                }
            }
            if (members.isNotEmpty() && !keeping) PTextAction("存为常用小组", { keeping = true }, Modifier.align(Alignment.CenterHorizontally).testTag("team-keep"),
                leading = PocketIcons.Inventory2)
            val changed = members != seated
            val reason = when { s.canTeam(chat) -> null; !s.online -> "连接电脑后可用"; s.teamPending -> "正在保存"; else -> "这条对话现在不能带小组" }
            if (reason != null && changed) PText(reason, Modifier.fillMaxWidth().padding(horizontal = 4.dp), style = Pocket.type.caption, color = c.inkMuted)
            // Saved, the sheet has done its part: the members stand above the composer, ready to be addressed.
            PButton(if (members.isEmpty() && room != null) "解散小组" else "保存", { onSave(members); onDismiss() }, Modifier.fillMaxWidth().testTag("team-save"),
                kind = if (members.isEmpty() && room != null) PButtonKind.Danger else PButtonKind.Primary, enabled = changed && reason == null, busy = s.teamPending)
        }
    }
}

/** One member being added or changed: what it is called, which agent plays it, and what its part is. */
@Composable
private fun TeamRoleEditor(initial: TeamRole?, taken: List<String>, agents: List<Pair<String, String>>, s: PocketState, onCancel: () -> Unit, onDone: (TeamRole) -> Unit) {
    val c = Pocket.colors
    val presets = remember { TeamPresets.map { TeamPreset(tr(it.name), tr(it.brief)) } }
    var name by rememberSaveable { mutableStateOf(initial?.name.orEmpty()) }
    var agent by rememberSaveable { mutableStateOf(initial?.agent ?: agents.first().first) }
    var brief by rememberSaveable { mutableStateOf(initial?.brief.orEmpty()) }
    val said = name.trim()
    val problem = when {
        said.isEmpty() -> null
        !TeamRole.validName(said) -> "名字里不能有空格、@ 和标点"
        taken.any { it.equals(said, ignoreCase = true) } -> "已经有叫这个名字的成员"
        else -> null
    }
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).testTag("team-role-editor").padding(horizontal = 16.dp).padding(bottom = 16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            presets.forEach { preset -> key(preset.name) {
                PPill(preset.name, said == preset.name, {
                    // A part's own words go with its name, unless the reader has written the part themselves.
                    if (brief.isBlank() || presets.any { it.brief == brief }) brief = preset.brief
                    name = preset.name
                }, Modifier.testTag("team-preset:${preset.name}"))
            } }
        }
        PTextField(name, { name = it.take(TeamRole.NameLimit) }, Modifier.fillMaxWidth().testTag("team-role-name"), label = "名字", placeholder = "在对话里 @ 它用的名字", singleLine = true)
        if (problem != null) PText(problem, Modifier.padding(horizontal = 4.dp).testTag("team-role-problem"), style = Pocket.type.caption, color = c.danger)
        PText("由谁来做", Modifier.padding(horizontal = 4.dp).semantics { heading() }, style = Pocket.type.labelSmall, color = c.inkMuted)
        Column(Modifier.fillMaxWidth().selectableGroup(), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            agents.forEach { (id, label) -> key(id) {
                val info = s.agents.firstOrNull { it.id == id }
                CreationAgentRow(id, label, info?.let(::creationAgentNote), agent == id, true, Modifier.testTag("team-role-agent:$id"),
                    caution = info?.reason == AgentUnavailableException.AuthRequired || info?.reason == AgentUnavailableException.StartFailed,
                    running = info?.online == true && info.reason == null) { agent = id }
            } }
        }
        PTextField(brief, { brief = it.take(TeamRole.BriefLimit) }, Modifier.fillMaxWidth().testTag("team-role-brief"), label = "分工", minLines = 3, maxLines = 8,
            placeholder = "它负责什么、不碰什么。每次叫它时都会告诉它")
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            PButton("取消", onCancel, Modifier.weight(1f).testTag("team-role-cancel"), kind = PButtonKind.Secondary)
            PButton(if (initial == null) "加入小组" else "好", { onDone(TeamRole(said, agent, initial?.model, brief.trim())) }, Modifier.weight(1f).testTag("team-role-done"),
                enabled = said.isNotEmpty() && problem == null)
        }
    }
}

/**
 * One turn of a member, where it stands in the conversation: the reader's words if this member is the first they
 * were for, then who is speaking, then what it did and answered as its own conversation would show it. A line in the
 * agent's colour runs down its side, so that who a stretch of the conversation belongs to is seen without reading.
 */
@Composable
internal fun TeamBlockView(block: TeamBlock, timeline: NativeTimeline?, expansions: Set<String>, online: Boolean, onExpand: (String) -> Unit, onDetail: (TimelineItem) -> Unit,
    onMember: (TeamMember) -> Unit, modifier: Modifier = Modifier) {
    val c = Pocket.colors
    val scope = block.thread.encoded
    val rail = AgentLooks.accent(block.member.agent) ?: c.inkMuted
    Column(modifier.fillMaxWidth().testTag(block.key)) {
        if (block.leads && block.said != null) Box(Modifier.padding(top = 16.dp)) {
            TranscriptRowView(block.said, scope, true, {}, onDetail, timeline = timeline, online = online)
        }
        Column(Modifier.fillMaxWidth().padding(top = 12.dp).drawBehind {
            drawRoundRect(rail.copy(alpha = .55f), Offset(0f, 4.dp.toPx()), Size(2.dp.toPx(), size.height - 8.dp.toPx()), CornerRadius(1.dp.toPx()))
        }.padding(start = 12.dp)) {
            Row(Modifier.heightIn(min = 36.dp).clip(PocketRadii.control).pocketPressable(role = Role.Button, pressedScale = .98f, highlight = false) { onMember(block.member) }
                .testTag("team-speaker:${block.member.name}").semantics(mergeDescendants = true) { stateDescription = tr(if (block.running) "进行中" else "已完成") },
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PAgentMark(block.member.agent, Modifier.size(18.dp), working = block.running)
                PText(block.member.name, style = Pocket.type.label, maxLines = 1, translate = false)
                PText(block.member.agentName, style = Pocket.type.caption, color = c.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
                block.askedBy?.let { PBadge(teamAsker(it), dense = true) }
            }
            block.rows.forEach { row -> key(row.key) {
                Box(Modifier.fillMaxWidth().padding(top = if (row.kind == TranscriptKind.Answer) 8.dp else 2.dp).testTag("team-row:${row.key}")) {
                    TranscriptRowView(row, scope, row.kind == TranscriptKind.User || row.key in expansions, { onExpand(row.key) }, onDetail,
                        activityExpansions = expansions, onActivityExpansion = onExpand, timeline = timeline, online = online)
                }
            } }
            // Over, with nothing answered: stopped, or failed. Said, so that the block is not a name with nothing under it.
            if (block.unanswered) Row(Modifier.padding(top = 6.dp, bottom = 2.dp).testTag("team-ended:${block.member.name}"), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                val failed = block.status == "failed"
                PIcon(if (failed) PocketIcons.ErrorOutline else PocketIcons.StopCircle, null, Modifier.size(14.dp), tint = if (failed) c.danger else c.inkMuted)
                PText(if (failed) "没有完成" else "已停止", style = Pocket.type.bodySmall, color = if (failed) c.danger else c.inkMuted)
            }
            // Nothing to show of it yet, or nothing new: it is still at it.
            if (block.running && block.rows.none { it.kind == TranscriptKind.Answer }) Row(Modifier.padding(top = 6.dp, bottom = 2.dp).testTag("team-working:${block.member.name}"),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PText(if (block.member.status == "waiting") "等你确认" else "正在工作", style = Pocket.type.bodySmall, color = if (block.member.status == "waiting") c.warning else c.inkMuted)
                if (block.member.status != "waiting") PDots(dot = 4.dp, color = c.inkMuted)
            }
        }
    }
}

/**
 * What the reader just said to members, on its way to them: the words where a message of theirs stands, and whom they
 * are for. Where none of them could be started it says so and stays, to be said again or taken back to the composer.
 */
@Composable
internal fun TeamSendingView(outgoing: TeamOutgoing, room: TeamRoom?, modifier: Modifier = Modifier, onRetry: () -> Unit = {}, onForget: () -> Unit = {}) {
    val c = Pocket.colors
    val names = outgoing.members.joinToString("、")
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
            } else Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                outgoing.members.forEach { name -> room?.member(name)?.let { member -> PAgentMark(member.agent, Modifier.size(14.dp), working = true) } }
                PText("正在叫 $names", style = Pocket.type.caption, color = c.inkMuted)
                PDots(dot = 3.dp, color = c.inkMuted)
            }
        }
    }
}
