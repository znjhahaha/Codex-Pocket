package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*

/**
 * What the team's sheet asks to have done. Everything here is asked of the computer by this phone: a team is seated,
 * spoken to and steered from the phone.
 */
internal class TeamActions(
    /** The team as it is to be from now on: its members, and its rules where they are given. None, and there is no team. */
    val save: (List<TeamRole>, TeamRules?) -> Unit = { _, _ -> },
    val rules: (TeamRules) -> Unit = {},
    val keep: (String, List<TeamRole>, String?) -> Unit = { _, _, _ -> },
    val forget: (String) -> Unit = {},
    /** Puts a member's name into the message being written. */
    val mention: (String) -> Unit = {},
    /** Stops one member, or all of them. */
    val stop: (String?) -> Unit = {},
    val again: (String) -> Unit = {},
    val unqueue: (String, String?) -> Unit = { _, _ -> },
    val reset: (String) -> Unit = {},
    /** What was asked and not started: started after all, or forgotten. */
    val held: (String?, Boolean) -> Unit = { _, _ -> },
    /** Has the first review the work of the others named. */
    val review: (String, List<String>) -> Unit = { _, _ -> },
    val open: (TeamMember) -> Unit = {})

/** Who asked, as the sheet names them: the reader, the lead by its agent's name, or a member. */
private fun teamWho(by: String, lead: String): String = when (by) { "user" -> "你"; "lead" -> lead; else -> by }

/** Why something asked was not started. */
internal fun teamHeldReason(reason: String): String = when (reason) {
    "relay_off" -> "成员互相叫已关闭"
    "delegate_off" -> "主持派活已关闭"
    else -> "接力到了上限"
}

/**
 * The conversation's team. Without one, this is where it is seated: parts a team often has, each played by an agent
 * this computer can run. With one, it is the team at a glance (who is at what, what waits to be decided, the rules it
 * works by) and a page for each member, with all there is to do about it. The members stand in a row at the top and
 * the one chosen is marked by a drop that flows from one to the next. [initial] is the member to open on.
 */
@Composable
internal fun TeamPanel(s: PocketState, initial: String?, onDismiss: () -> Unit, actions: TeamActions) {
    val chat = s.selected ?: return
    val room = s.teamFor(chat)
    val agents = remember(s.agents) { s.collabAgents() }
    val lead = s.agentMark(chat) ?: "Codex"
    var shown by rememberSaveable { mutableStateOf(initial.orEmpty()) }
    // -1 is a member being added; any other is the one being changed.
    var editing by rememberSaveable { mutableStateOf<Int?>(null) }
    // Members being seated before there is a team to seat them in.
    var seating by remember(room?.id) { mutableStateOf(emptyList<TeamRole>()) }
    val members = room?.members?.map { it.role } ?: seating
    val page = room?.member(shown)
    PSheet("小组", onDismiss, subtitle = if (editing == null && page == null) "在这条对话里用 @ 叫成员干活；不带 @ 的话还是说给 $lead" else null, maxHeightFraction = .92f) {
        val at = editing
        when {
            at != null -> TeamRoleEditor(members.getOrNull(at), members.filterIndexed { index, _ -> index != at }.map { it.name }, agents, s, onCancel = { editing = null },
                onRemove = if (at in members.indices) ({
                    val rest = members.filterIndexed { index, _ -> index != at }
                    if (room == null) seating = rest else { actions.save(rest, null); if (rest.isEmpty()) onDismiss() }
                    shown = ""; editing = null
                }) else null) { role ->
                val next = if (at in members.indices) members.mapIndexed { index, old -> if (index == at) role else old } else members + role
                if (room == null) seating = next else { actions.save(next, null); shown = role.name }
                editing = null
            }
            room == null -> TeamSeating(s, chat, seating, agents, onChange = { seating = it }, onEdit = { editing = it }, onForget = actions.forget) {
                actions.save(seating, null); onDismiss()
            }
            else -> {
                TeamSwitcher(room, shown, canAdd = room.members.size < 8 && s.canTeam(chat), onSelect = { shown = it }, onAdd = { editing = -1 })
                PSwap(page?.name.orEmpty(), Modifier.fillMaxWidth().weight(1f, fill = false), contentAlignment = Alignment.TopCenter, blur = 5.dp, scale = .97f, label = "team-page") { name ->
                    val member = room.member(name)
                    if (member == null) TeamOverview(s, chat, room, lead, actions, onMember = { shown = it }, onDismiss = onDismiss)
                    else TeamMemberPage(s, room, member, lead, actions, onEdit = { editing = room.members.indexOfFirst { it.name == member.name }.takeIf { it >= 0 } }, onDismiss = onDismiss)
                }
            }
        }
    }
}

/**
 * The team in a row: the team itself first, then each member as its drop with its name under it. The one chosen has a
 * drop of the accent behind it, which is drawn out between two members while it goes from one to the other.
 */
@Composable
private fun TeamSwitcher(room: TeamRoom, shown: String, canAdd: Boolean, onSelect: (String) -> Unit, onAdd: () -> Unit) {
    val c = Pocket.colors
    val names = listOf("") + room.members.map { it.name }
    val selected = names.indexOf(shown).coerceAtLeast(0)
    val slide = rememberPSlide(names.size, selected, haptic = null) { onSelect(names[it]) }
    val scroll = rememberScrollState()
    val cell = 66.dp
    val density = LocalDensity.current
    // The member chosen is brought into view, wherever in the row it stands.
    LaunchedEffect(selected) { scroll.animateScrollTo(with(density) { ((selected - 1.5f) * cell.toPx()).toInt().coerceAtLeast(0) }, PocketMotion.page()) }
    val path = remember { Path() }
    val thumb = c.accentSoft
    val busy = room.members.any { it.busy }
    Row(Modifier.fillMaxWidth().horizontalScroll(scroll).padding(horizontal = 12.dp).testTag("team-switcher"), verticalAlignment = Alignment.Top) {
        Row(Modifier.drawBehind { drawLiquidThumb(path, slide, cell.toPx(), 25.dp.toPx(), thumb, y = 30.dp.toPx()) }.selectableGroup()) {
            names.forEachIndexed { index, name -> key(name) {
                val member = room.members.getOrNull(index - 1)
                val chosen = index == slide.shown
                val ink by animateColorAsState(if (chosen) c.ink else c.inkMuted, PocketMotion.color<Color>().orSnap(rememberPocketMotion()), label = "team-switch-ink")
                Column(Modifier.width(cell).clip(PocketRadii.control).pocketSelectable(index == selected, role = Role.Tab, pressedScale = .94f, highlight = false) { onSelect(name) }
                    .testTag(if (member == null) "team-switch-all" else "team-switch:${member.name}")
                    .semantics(mergeDescendants = true) { if (member != null) stateDescription = tr(teamStatus(member)) }.padding(top = 12.dp, bottom = 8.dp),
                    horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (member == null) PLiquidDrop(size = 36.dp, fill = c.fillStrong, halo = c.accent.copy(alpha = .14f), active = busy) {
                        PIcon(PocketIcons.Users, null, Modifier.size(17.dp), tint = ink)
                    } else TeamDrop(member.agent, member.status, size = 36.dp, seed = index)
                    PText(member?.name ?: "总览", style = Pocket.type.caption, color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = member == null)
                }
            } }
        }
        if (canAdd) Column(Modifier.width(cell).clip(PocketRadii.control).pocketPressable(role = Role.Button, pressedScale = .94f, highlight = false, onClick = onAdd)
            .testTag("team-add").padding(top = 12.dp, bottom = 8.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Box(Modifier.size(36.dp).clip(CircleShape).background(c.fill), contentAlignment = Alignment.Center) { PIcon(PocketIcons.Add, null, Modifier.size(17.dp), tint = c.inkMuted) }
            PText("添加", style = Pocket.type.caption, color = c.inkMuted, maxLines = 1)
        }
    }
}

/** A small title over a group of the sheet's rows. */
@Composable
private fun TeamHeading(text: String, modifier: Modifier = Modifier) =
    PText(text, modifier.padding(start = 4.dp, top = 6.dp).semantics { heading() }, style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted)

/** The team at a glance: each member and what it is at, what was asked and not started, the rules, and what is done with the team as a whole. */
@Composable
private fun TeamOverview(s: PocketState, chat: ChatEntity, room: TeamRoom, lead: String, actions: TeamActions, onMember: (String) -> Unit, onDismiss: () -> Unit) {
    val c = Pocket.colors
    val entrance = rememberPocketEntrance(room.id)
    var keeping by rememberSaveable { mutableStateOf(false) }
    var leaving by rememberSaveable { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).testTag("team-sheet").padding(horizontal = 16.dp).padding(top = 6.dp, bottom = 16.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Column(Modifier.fillMaxWidth().clip(PocketRadii.card).background(c.sunken).padding(6.dp).pocketResize(), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            room.members.forEachIndexed { index, member -> key(member.name) {
                Row(Modifier.fillMaxWidth().pocketEntrance(entrance, index).heightIn(min = 64.dp).clip(PocketRadii.control).pocketPressable(role = Role.Button, pressedScale = .985f) { onMember(member.name) }
                    .testTag("team-role:${member.name}").padding(start = 8.dp, top = 8.dp, bottom = 8.dp, end = 2.dp), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    TeamDrop(member.agent, member.status, size = 38.dp, seed = index)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            PText(member.name, Modifier.weight(1f, fill = false), style = Pocket.type.label, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
                            PText(member.agentName, style = Pocket.type.caption, color = c.inkFaint, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
                            if (member.waiting > 0) PBadge("+${member.waiting}", dense = true, translate = false)
                        }
                        TeamDoing(member, lead)
                    }
                    if (member.busy) {
                        member.startedAt?.let { TeamElapsed(it) }
                        PIconButton(PocketIcons.StopCircle, "停止 ${member.name}", { actions.stop(member.name) }, Modifier.testTag("team-lane-stop:${member.name}"), tint = c.inkMuted)
                    } else PIcon(PocketIcons.ChevronRight, null, Modifier.padding(end = 12.dp).size(16.dp), tint = c.inkFaint)
                }
            } }
        }
        if (room.working.size > 1) PButton("全部停止", { actions.stop(null) }, Modifier.fillMaxWidth().testTag("team-stop-all"), kind = PButtonKind.Secondary, leading = PocketIcons.StopCircle)
        // Asked by one of the team and not started: the reader's to decide.
        PExpand(room.held.isNotEmpty()) {
            Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                TeamHeading("等你决定")
                room.held.forEach { held -> key(held.id) {
                    Column(Modifier.fillMaxWidth().clip(PocketRadii.control).background(c.warningSoft.copy(alpha = .5f)).testTag("team-held:${held.id}").padding(start = 12.dp, end = 6.dp, top = 10.dp, bottom = 4.dp)) {
                        PText("${teamWho(held.by, lead)} 想叫 ${held.to}", style = Pocket.type.labelSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        PText(held.text, Modifier.padding(top = 2.dp), style = Pocket.type.bodySmall, color = c.inkMuted, maxLines = 3, overflow = TextOverflow.Ellipsis, translate = false)
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                            PText(teamHeldReason(held.reason), Modifier.weight(1f), style = Pocket.type.caption, color = c.inkFaint, maxLines = 1)
                            PTextAction("不用", { actions.held(held.id, false) }, Modifier.testTag("team-held-drop:${held.id}"))
                            PTextAction("让它去", { actions.held(held.id, true) }, Modifier.testTag("team-held-start:${held.id}"), tint = c.accent, leading = PocketIcons.Play)
                        }
                    }
                } }
            }
        }
        if (room.notice == "chain_limit" && room.held.isEmpty()) PText("成员之间已经接力到了上限，接下来叫谁由你来定", Modifier.padding(horizontal = 4.dp).testTag("team-notice"),
            style = Pocket.type.caption, color = c.inkMuted)
        if (s.teamOps) TeamRulesCard(room, lead, s.canTeam(chat), actions.rules)
        PExpand(keeping) {
            var name by rememberSaveable { mutableStateOf("") }
            Row(Modifier.fillMaxWidth().padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PTextField(name, { name = it.take(40) }, Modifier.weight(1f).testTag("team-keep-name"), placeholder = "给这个小组起个名字", singleLine = true)
                PButton("存下", { actions.keep(name, room.members.map { it.role }, chat.cwd.takeIf(String::isNotBlank)); keeping = false; name = "" }, Modifier.testTag("team-keep-save"),
                    kind = PButtonKind.Secondary, enabled = name.isNotBlank())
            }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
            if (!keeping) PTextAction("存为常用小组", { keeping = true }, Modifier.testTag("team-keep"), leading = PocketIcons.Inventory2) else Spacer(Modifier.size(1.dp))
            PTextAction("解散小组", { leaving = true }, Modifier.testTag("team-leave"), enabled = s.canTeam(chat), tint = c.danger)
        }
    }
    if (leaving) PDialog("解散这个小组？", { leaving = false }, "解散", { leaving = false; actions.save(emptyList(), null); onDismiss() },
        text = "这条对话回到只有 $lead。成员说过的话还在各自的对话里。", destructive = true)
}

/** What a member is at, in a line or two: what it was asked while it works, why it stands still, or what it last said. */
@Composable
private fun TeamDoing(member: TeamMember, lead: String) {
    val c = Pocket.colors
    val (words, ink, own) = when {
        member.status == "failed" -> Triple(teamFailure(member) ?: "没有启动", c.danger, false)
        member.status == "waiting" -> Triple("等你确认一步操作", c.warning, false)
        member.busy -> member.asked?.text?.takeIf(String::isNotBlank)?.let { Triple(it, c.inkMuted, true) } ?: Triple(teamStatus(member), c.inkMuted, false)
        member.said != null -> Triple(member.said.text, c.inkMuted, true)
        !member.begun -> Triple(member.brief.lineSequence().firstOrNull()?.takeIf(String::isNotBlank) ?: "还没有叫过它", c.inkFaint, member.brief.isNotBlank())
        else -> Triple("空闲", c.inkFaint, false)
    }
    // Someone's own words are shown as written, without their line breaks.
    PText(if (own) words.lineSequence().map(String::trim).filter(String::isNotEmpty).joinToString(" ") else words, style = Pocket.type.bodySmall, color = ink, maxLines = 2,
        overflow = TextOverflow.Ellipsis, translate = !own)
}

/** The rules a team works by. Each is kept on the computer the moment it is changed. */
@Composable
private fun TeamRulesCard(room: TeamRoom, lead: String, enabled: Boolean, onRules: (TeamRules) -> Unit) {
    val c = Pocket.colors
    // What was just chosen is shown at once; the computer's answer then says the same.
    var rules by remember(room.rules) { mutableStateOf(room.rules) }
    fun set(next: TeamRules) { rules = next; onRules(next) }
    TeamHeading("规则")
    Column(Modifier.fillMaxWidth().clip(PocketRadii.card).background(c.sunken).testTag("team-rules").padding(vertical = 4.dp)) {
        TeamRule("$lead 可以派活", "它在回答里 @ 哪个成员，哪个成员就开工", rules.delegate, enabled, "team-rule-delegate") { set(rules.copy(delegate = it)) }
        TeamRule("成员可以互相叫", "一个成员需要另一个帮忙时，直接叫它", rules.relay, enabled, "team-rule-relay") { set(rules.copy(relay = it)) }
        TeamRule("做完后回到 $lead", "它派出去的活都做完后，自动回来汇总", rules.conclude, enabled, "team-rule-conclude") { set(rules.copy(conclude = it)) }
        Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(start = 14.dp, end = 10.dp, top = 6.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Column(Modifier.weight(1f)) {
                PText("最多接力几层", style = Pocket.type.label)
                PText("从你说一句话起，活最多被转手几次", style = Pocket.type.caption, color = c.inkMuted)
            }
            TeamDepth(rules.depth, enabled) { set(rules.copy(depth = it)) }
        }
    }
}

@Composable
private fun TeamRule(title: String, note: String, on: Boolean, enabled: Boolean, tag: String, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).pocketToggleable(on, enabled, pressedScale = .99f) { onChange(it) }.testTag(tag)
        .padding(start = 14.dp, end = 10.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Column(Modifier.weight(1f)) {
            PText(title, style = Pocket.type.label)
            PText(note, style = Pocket.type.caption, color = Pocket.colors.inkMuted)
        }
        PSwitch(on, null, enabled = enabled)
    }
}

/** One, two or three: a choice whose mark is a drop that flows to the number chosen, by a tap or carried under a finger. */
@Composable
private fun TeamDepth(depth: Int, enabled: Boolean, onDepth: (Int) -> Unit) {
    val c = Pocket.colors
    val slide = rememberPSlide(3, depth - 1, enabled) { onDepth(it + 1) }
    val path = remember { Path() }
    val thumb = c.surface
    Row(Modifier.width(132.dp).height(44.dp).clip(PocketRadii.capsule).background(c.fill).pocketSlide(slide).drawBehind {
        drawLiquidThumb(path, slide, size.width / 3f, size.height / 2f - 4.dp.toPx(), thumb)
    }.testTag("team-depth").selectableGroup()) {
        repeat(3) { index ->
            val ink by animateColorAsState(if (index == slide.shown) c.ink else c.inkMuted, PocketMotion.color<Color>().orSnap(rememberPocketMotion()), label = "team-depth-ink")
            Box(Modifier.weight(1f).fillMaxHeight().clip(PocketRadii.capsule).pocketSelectable(index == depth - 1, enabled, Role.Tab, pressedScale = .94f, highlight = false) { onDepth(index + 1) }
                .testTag("team-depth:${index + 1}").semantics { contentDescription = tr("${index + 1} 层") }, contentAlignment = Alignment.Center) {
                PText("${index + 1}", style = Pocket.type.label, color = ink, translate = false)
            }
        }
    }
}

/**
 * All there is to say and do about one member: the agent that plays it and how it stands, what it is at and what it
 * last said, what waits for it, its part, and what the reader can have done: address it, stop it, have it do the last
 * thing again, have its work reviewed, read it alone, give it a fresh conversation, take it out of the team.
 */
@Composable
private fun TeamMemberPage(s: PocketState, room: TeamRoom, member: TeamMember, lead: String, actions: TeamActions, onEdit: () -> Unit, onDismiss: () -> Unit) {
    val c = Pocket.colors
    var resetting by rememberSaveable(member.name) { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).testTag("team-member").padding(horizontal = 16.dp).padding(top = 6.dp, bottom = 16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            TeamDrop(member.agent, member.status, size = 52.dp)
            Column(Modifier.weight(1f)) {
                PText(member.name, style = Pocket.type.title, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    PText(member.agentName, Modifier.weight(1f, fill = false), style = Pocket.type.caption, color = c.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
                    PText("·", style = Pocket.type.caption, color = c.inkFaint, translate = false)
                    PSwapText(teamStatus(member), Modifier.testTag("team-member-status"), style = Pocket.type.caption,
                        color = when (member.status) { "waiting" -> c.warning; "failed" -> c.danger; "idle" -> c.inkMuted; else -> c.positive })
                }
            }
            if (member.busy) member.startedAt?.let { TeamElapsed(it) }
        }
        teamFailure(member)?.let { PText(it, Modifier.fillMaxWidth().padding(horizontal = 4.dp).testTag("team-member-failure"), style = Pocket.type.bodySmall, color = c.danger) }
        if (member.status == "waiting") PText("${member.name} 在等你确认一步操作，回到对话里就能看到。", Modifier.padding(horizontal = 4.dp), style = Pocket.type.bodySmall, color = c.warning)
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (member.busy) PButton("停止", { actions.stop(member.name) }, Modifier.weight(1f).testTag("team-member-stop"), kind = PButtonKind.Secondary, leading = PocketIcons.StopCircle)
            else if (s.teamOps && member.asked != null) PButton(if (member.status == "failed") "重试" else "再做一次", { actions.again(member.name) },
                Modifier.weight(1f).testTag("team-member-again"), kind = PButtonKind.Secondary, enabled = s.online, leading = PocketIcons.Refresh)
            PButton("叫 ${member.name}", { actions.mention(member.name); onDismiss() }, Modifier.weight(1f).testTag("team-member-mention"), leading = PocketIcons.AlternateEmail)
        }
        member.asked?.takeIf { it.text.isNotBlank() }?.let { asked ->
            TeamNote(if (member.busy) "${teamWho(asked.by, lead)} 让它做" else "上次 ${teamWho(asked.by, lead)} 让它做", asked.text, "team-member-asked", if (asked.review) "评审" else null)
        }
        member.said?.let { TeamNote("它上次说", it.text, "team-member-said") }
        PExpand(member.queued.isNotEmpty()) {
            Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    TeamHeading("排着队的 ${member.queued.size} 件", Modifier.weight(1f))
                    if (member.queued.size > 1) PTextAction("都不做了", { actions.unqueue(member.name, null) }, Modifier.testTag("team-queue-clear"))
                }
                Column(Modifier.fillMaxWidth().clip(PocketRadii.control).background(c.sunken).pocketResize()) {
                    member.queued.forEach { queued -> key(queued.id) {
                        Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag("team-queued:${queued.id}").padding(start = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f).padding(vertical = 6.dp)) {
                                PText(queued.text.lineSequence().map(String::trim).filter(String::isNotEmpty).joinToString(" "), style = Pocket.type.bodySmall, maxLines = 2,
                                    overflow = TextOverflow.Ellipsis, translate = false)
                                PText("${teamWho(queued.by, lead)} 叫的", style = Pocket.type.caption, color = c.inkFaint, maxLines = 1)
                            }
                            PIconButton(PocketIcons.Close, "不做这一件", { actions.unqueue(member.name, queued.id) }, Modifier.testTag("team-queued-drop:${queued.id}"), tint = c.inkMuted)
                        }
                    } }
                }
            }
        }
        Column(Modifier.fillMaxWidth().clip(PocketRadii.control).background(c.sunken).pocketPressable(role = Role.Button, pressedScale = .99f, enabled = s.canTeam(), onClick = onEdit)
            .testTag("team-member-part").padding(start = 12.dp, end = 12.dp, top = 10.dp, bottom = 10.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                PText("分工", Modifier.weight(1f), style = Pocket.type.labelSmall, color = c.inkMuted)
                PIcon(PocketIcons.Edit, null, Modifier.size(14.dp), tint = c.inkFaint)
            }
            PText(member.brief.ifBlank { tr("还没有写。写上它负责什么、不碰什么，每次叫它时都会告诉它。") }, Modifier.testTag("team-member-brief"), style = Pocket.type.bodySmall,
                color = if (member.brief.isBlank()) c.inkFaint else Color.Unspecified, translate = false)
        }
        Column(Modifier.fillMaxWidth().clip(PocketRadii.card).background(c.sunken).padding(6.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            // A review of this member's work, by whoever is there to review; or, where it is the one that reviews, its review of the others'.
            if (s.teamOps && room.members.size > 1) {
                val reviewer = if (member.reviews) member else room.reviewers(listOf(member.name)).firstOrNull()
                if (member.reviews) PRow("让 ${member.name} 评审大家的改动", { actions.review(member.name, emptyList()); onDismiss() }, Modifier.testTag("team-member-review"),
                    icon = PocketIcons.Checklist, subtitle = "只看不改，按严重程度列出问题", enabled = s.online && !s.teamPending)
                else if (reviewer != null) PRow("请 ${reviewer.name} 评审它的改动", { actions.review(reviewer.name, listOf(member.name)); onDismiss() }, Modifier.testTag("team-member-review"),
                    icon = PocketIcons.Checklist, subtitle = "只看不改，按严重程度列出问题", enabled = s.online && !s.teamPending && member.begun)
            }
            PRow("单独打开它的对话", { actions.open(member); onDismiss() }, Modifier.testTag("team-member-open"), icon = PocketIcons.ArrowForward,
                subtitle = "它做过的每一步都在那里", enabled = member.begun)
            if (s.teamOps) PRow("换一个新对话", { resetting = true }, Modifier.testTag("team-member-reset"), icon = PocketIcons.RefreshCw,
                subtitle = "它放下之前的上下文，下次叫它时从头告诉它", enabled = member.begun && !member.busy && s.online)
        }
    }
    if (resetting) PDialog("给 ${member.name} 换一个新对话？", { resetting = false }, "换新对话", { resetting = false; actions.reset(member.name) },
        text = "它现在的对话会归档。下次叫它时，Pocket 会把小组里说过的话从头告诉它。")
}

/** Something said, under who said it: a few lines that open in full at a tap. */
@Composable
private fun TeamNote(title: String, text: String, tag: String, badge: String? = null) {
    val c = Pocket.colors
    var open by rememberSaveable(tag, text) { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().clip(PocketRadii.control).background(c.sunken).pocketPressable(role = Role.Button, pressedScale = .99f, highlight = false) { open = !open }
        .testTag(tag).pocketResize().padding(horizontal = 12.dp, vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            PText(title, style = Pocket.type.labelSmall, color = c.inkMuted, maxLines = 1)
            badge?.let { PBadge(it, tone = PTone.Accent, dense = true) }
        }
        PText(text, style = Pocket.type.bodySmall, maxLines = if (open) Int.MAX_VALUE else 4, overflow = TextOverflow.Ellipsis, translate = false)
    }
}

/**
 * A team being seated in a conversation that has none: the parts a team often has, added and taken away at a tap
 * and seen as drops gathering into one pool; a team kept on the computer taken as it is; or a member named freely.
 * Nothing is begun by seating someone: a member starts the first time it is addressed.
 */
@Composable
private fun TeamSeating(s: PocketState, chat: ChatEntity, members: List<TeamRole>, agents: List<Pair<String, String>>, onChange: (List<TeamRole>) -> Unit, onEdit: (Int) -> Unit,
    onForget: (String) -> Unit, onSave: () -> Unit) {
    val c = Pocket.colors
    val presets = remember { TeamPresets.map { TeamPreset(tr(it.name), tr(it.brief)) } }
    // Whoever does most of the work here plays a part first; the reader changes it by a tap on the member.
    val usual = remember(agents, chat.agent) { agents.firstOrNull { it.first == chat.agent }?.first ?: agents.first().first }
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).testTag("team-sheet").padding(horizontal = 16.dp).padding(bottom = 16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        // The pool: who is in so far.
        Box(Modifier.fillMaxWidth().heightIn(min = 92.dp).clip(PocketRadii.card).background(c.sunken).pocketResize(), contentAlignment = Alignment.Center) {
            if (members.isEmpty()) PText("比如前端、后端、测试，各由一个 Agent 来做", Modifier.padding(20.dp), style = Pocket.type.bodySmall, color = c.inkMuted)
            else Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 8.dp, vertical = 10.dp), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                val arrivals = rememberPocketArrivals("team-seating")
                members.forEachIndexed { index, role -> key(role.name) {
                    Column(Modifier.width(72.dp).pocketArrival(arrivals, role.name, fromScale = .4f).clip(PocketRadii.control).pocketPressable(role = Role.Button, pressedScale = .94f, highlight = false) { onEdit(index) }
                        .testTag("team-role:${role.name}").padding(vertical = 6.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        TeamDrop(role.agent, "idle", size = 44.dp, seed = index, well = c.fillStrong)
                        PText(role.name, style = Pocket.type.labelSmall, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
                        PText(agents.firstOrNull { it.first == role.agent }?.second ?: agentDisplayName(role.agent), style = Pocket.type.caption, color = c.inkFaint, maxLines = 1,
                            overflow = TextOverflow.Ellipsis, translate = false)
                    }
                } }
            }
        }
        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            presets.forEach { preset -> key(preset.name) {
                val seated = members.any { it.name == preset.name }
                PPill(preset.name, seated, {
                    onChange(if (seated) members.filterNot { it.name == preset.name } else if (members.size < 8) members + TeamRole(preset.name, usual, null, preset.brief) else members)
                }, Modifier.testTag("team-quick:${preset.name}"), leading = if (seated) PocketIcons.Check else PocketIcons.Add)
            } }
            if (members.size < 8) PPill("自己起名", false, { onEdit(-1) }, Modifier.testTag("team-add"), leading = PocketIcons.Edit)
        }
        // Teams kept on the computer: one of this project first, then the rest.
        val kept = remember(s.teamTemplates, chat.cwd) { s.teamTemplates.sortedByDescending { it.cwd != null && homeFolder(it.cwd) == homeFolder(chat.cwd) } }
        if (kept.isNotEmpty()) Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            TeamHeading("常用小组")
            kept.forEach { template -> key(template.id) {
                PRow(template.name, { onChange(template.roles) }, Modifier.testTag("team-template:${template.id}"), icon = PocketIcons.Users,
                    subtitle = template.roles.joinToString("、") { it.name }, translate = false,
                    trailing = { PIconButton(PocketIcons.DeleteOutline, "删除常用小组 ${template.name}", { onForget(template.id) }, tint = c.inkMuted) })
            } }
        }
        val reason = when { s.canTeam(chat) -> null; !s.online -> "连接电脑后可用"; s.teamPending -> "正在保存"; else -> "这条对话现在不能带小组" }
        if (reason != null && members.isNotEmpty()) PText(reason, Modifier.fillMaxWidth().padding(horizontal = 4.dp), style = Pocket.type.caption, color = c.inkMuted)
        // Saved, the sheet has done its part: the members stand above the composer, ready to be addressed.
        PButton("开始", onSave, Modifier.fillMaxWidth().testTag("team-save"), enabled = members.isNotEmpty() && reason == null, busy = s.teamPending)
    }
}

/** One member being added or changed: what it is called, which agent plays it, and what its part is. */
@Composable
private fun TeamRoleEditor(initial: TeamRole?, taken: List<String>, agents: List<Pair<String, String>>, s: PocketState, onCancel: () -> Unit, onRemove: (() -> Unit)?,
    onDone: (TeamRole) -> Unit) {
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
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            // The member as it will stand in the team: the drop takes the look of the agent chosen below.
            TeamDrop(agent, "idle", size = 48.dp, ripple = agent)
            PTextField(name, { name = it.take(TeamRole.NameLimit) }, Modifier.weight(1f).testTag("team-role-name"), label = "名字", placeholder = "在对话里 @ 它用的名字", singleLine = true)
        }
        if (problem != null) PText(problem, Modifier.padding(horizontal = 4.dp).testTag("team-role-problem"), style = Pocket.type.caption, color = c.danger)
        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            presets.forEach { preset -> key(preset.name) {
                PPill(preset.name, said == preset.name, {
                    // A part's own words go with its name, unless the reader has written the part themselves.
                    if (brief.isBlank() || presets.any { it.brief == brief }) brief = preset.brief
                    name = preset.name
                }, Modifier.testTag("team-preset:${preset.name}"))
            } }
        }
        TeamHeading("由谁来做")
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
            PButton(if (initial == null) "加入小组" else "好", { onDone(TeamRole(said, agent, initial?.model?.takeIf { agent == initial.agent }, brief.trim())) }, Modifier.weight(1f).testTag("team-role-done"),
                enabled = said.isNotEmpty() && problem == null)
        }
        if (onRemove != null) PTextAction("移出小组", onRemove, Modifier.align(Alignment.CenterHorizontally).testTag("team-role-remove"), tint = c.danger, leading = PocketIcons.DeleteOutline)
    }
}
