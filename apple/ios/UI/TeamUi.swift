import SwiftUI
import PocketCore

/// TeamUi.kt: a conversation's team where it is spoken in — the dock above the composer, each member's turn set among
/// the conversation's rows, the rounds they work in together, and what is sent to them on its way.

// MARK: - What a team says

/// How a member stands, in a word.
func teamStatus(_ member: TeamMember) -> String {
    switch member.status {
    case "starting": return "正在开始"
    case "running": return "进行中"
    case "waiting": return "等你确认"
    case "failed": return "没有启动"
    default: return "空闲"
    }
}

/// Why a member could not be started or did not finish, where the computer said.
func teamFailure(_ member: TeamMember) -> String? {
    guard let error = member.error else { return nil }
    switch error {
    case "agent_not_installed": return "电脑上未安装 \(member.agentName)"
    case "agent_auth_required": return "\(member.agentName) 还没有登录，请先在电脑上登录"
    case "agent_start_failed", "agent_adapter_missing": return "\(member.agentName) 没有启动起来"
    case "runtime_offline", "runtime_unavailable": return "\(member.agentName) 在电脑上没有运行"
    case "turn_failed": return "上一轮没有完成"
    default: return "没能开始"
    }
}

/// Who asked a member, as it is said beside its name: the lead, or another member.
func teamAsker(_ by: String) -> String { by == "lead" ? "主持叫的" : "\(by) 叫的" }

/// How long something took, in the largest two units that say it.
func teamTook(_ millis: Int64) -> String {
    let seconds = max(0, millis / 1000)
    if seconds < 60 { return "\(seconds) 秒" }
    if seconds < 3600 { return seconds % 60 == 0 ? "\(seconds / 60) 分" : "\(seconds / 60) 分 \(seconds % 60) 秒" }
    return "\(seconds / 3600) 小时 \(seconds % 3600 / 60) 分"
}

/// The colour a member's drop takes from the agent that plays it: the agent's own, or the app's accent.
func teamTint(_ agent: String) -> Color { AgentLooks.accent(agent) ?? PColor.accent }

/// A clock's words: minutes and seconds under an hour, then hours, minutes and seconds.
func teamElapsedLabel(_ seconds: Int64) -> String {
    let value = max(0, seconds)
    if value < 3600 { return "\(value / 60):" + String(format: "%02lld", value % 60) }
    return "\(value / 3600):" + String(format: "%02lld:%02lld", value % 3600 / 60, value % 60)
}

/// What a team is at, for where its conversation is listed: who waits for the reader, or who is at work; nothing when all of them rest.
func teamHomeState(_ room: TeamRoom) -> String? {
    let waiting = room.members.filter { $0.status == "waiting" }
    if !waiting.isEmpty { return waiting.map(\.name).joined(separator: "、") + " 等你确认" }
    let working = room.working
    if !working.isEmpty { return working.map(\.name).joined(separator: "、") + " 在做" }
    if !room.held.isEmpty { return "\(room.held.count) 个请求等你决定" }
    return nil
}

/// What a review is asked for in, as the reader would say it: of the members named, or of everyone's work.
func teamReviewWords(_ of: [String]) -> String {
    of.isEmpty ? "审一下大家最近的改动" : "审一下 \(of.joined(separator: "、")) 的改动"
}

/// Whether a member's turn is shown in brief: the reader's choice where they made one, else only a turn under way beside others.
func teamFolded(_ block: TeamBlock, _ round: TeamRound?, _ expansions: Set<String>) -> Bool {
    if expansions.contains("team-shut:\(block.key)") { return true }
    if expansions.contains("team-open:\(block.key)") { return false }
    return block.running && round != nil
}

/// Turns a member's turn over between in brief and in full, through `toggle`, which adds or removes one key.
func teamFold(_ block: TeamBlock, _ round: TeamRound?, _ expansions: Set<String>, toggle: (String) -> Void) {
    let shut = "team-shut:\(block.key)", open = "team-open:\(block.key)"
    let usual = block.running && round != nil
    if teamFolded(block, round, expansions) {
        if expansions.contains(shut) { toggle(shut) }
        if usual && !expansions.contains(open) { toggle(open) }
    } else {
        if expansions.contains(open) { toggle(open) }
        if !usual && !expansions.contains(shut) { toggle(shut) }
    }
}

/// How long a member's step may go on saying nothing new before it is said to have stalled.
let TeamStall: Int64 = 3 * 60_000

/// What a member at work is at, in a few words, from the last thing its turn shows: `doing` is that thing's own line where it is a step under way.
func teamDoing(_ row: ConversationRow?, waiting: Bool, doing: () -> String) -> String {
    if waiting { return "等你确认" }
    guard let row, let item = row.items.last else { return "正在工作" }
    if row.teamKind == .answer { return "正在回答" }
    if item.kind == "reasoning" { return "正在思考" }
    if item.kind == "agentMessage" { return "正在说明" }
    if item.complete { return "正在想下一步" }
    let said = doing().trimmingCharacters(in: .whitespacesAndNewlines)
    return said.isEmpty ? "正在工作" : said
}

/// Who asked, as the sheet names them: the reader, the lead by its agent's name, or a member.
func teamWho(_ by: String, _ lead: String) -> String {
    if by == "user" { return "你" }
    if by == "lead" { return lead }
    return by
}

/// Why something asked was not started.
func teamHeldReason(_ reason: String) -> String {
    switch reason {
    case "relay_off": return "成员互相叫已关闭"
    case "delegate_off": return "主持派活已关闭"
    case "queue_full": return "它排队的事满了"
    case "start_failed": return "没能开始，要你再叫一次"
    case "stopped": return "你停掉了它"
    default: return "接力到了上限"
    }
}

/// The first lines of an answer, without what markdown draws rather than says.
func teamMarkdownPreview(_ text: String) -> String {
    var lines: [String] = []
    for raw in text.components(separatedBy: .newlines) {
        var line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("```") { continue }
        if line.isEmpty { if !lines.isEmpty { break }; continue }
        while line.hasPrefix("#") { line.removeFirst() }
        if line.hasPrefix(">") { line.removeFirst() }
        line = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "").trimmingCharacters(in: .whitespaces)
        if !line.isEmpty { lines.append(line) }
        if lines.count >= 3 { break }
    }
    return lines.joined(separator: " ")
}

/// A number the protocol may have written as an integer, a decimal or a string of digits.
func teamInt(_ value: JSON) -> Int64? {
    switch value {
    case .integer(let v): return v
    case .unsigned(let v): return Int64(exactly: v)
    case .number(let v): return Int64(v)
    case .string(let v): return Int64(v.trimmingCharacters(in: .whitespacesAndNewlines))
    default: return nil
    }
}

// MARK: - Drops and badges

/// A member as a drop: the mark of the agent that plays it, in a body that is the colour of what went wrong when it
/// failed and draws breath while it waits for the reader. `status` is a member's (`idle`, `starting`, `running`, `waiting`, `failed`).
struct TeamDrop: View {
    let agent: String
    let status: String
    var size: CGFloat = 28
    var well: Color = PColor.fillStrong
    init(agent: String, status: String, size: CGFloat = 28, well: Color = PColor.fillStrong) {
        self.agent = agent; self.status = status; self.size = size; self.well = well
    }
    var body: some View {
        let tint = teamTint(agent)
        let working = status == "running" || status == "starting"
        let waiting = status == "waiting"
        let failed = status == "failed"
        ZStack {
            Circle().fill(waiting ? PColor.warningSoft : failed ? PColor.dangerSoft : well)
            if working { Circle().fill(tint.opacity(0.22)) }
            AgentMark(agent: agent, size: size * 0.56, tint: failed ? PColor.onDangerSoft : nil, working: working)
        }.frame(width: size, height: size)
            .background {
                if waiting || working {
                    Circle().strokeBorder(tint.opacity(0.16), lineWidth: 2).scaleEffect(1.16)
                }
            }
    }
}

/// A few agents' marks run together into one, each in its own round body, at work while its member is.
struct TeamCluster: View {
    let agents: [String]
    var active: [Bool] = []
    var size: CGFloat = 26
    var step: CGFloat = 19
    var fill: Color = PColor.fillStrong
    var body: some View {
        ZStack(alignment: .leading) {
            ForEach(Array(agents.enumerated()), id: \.offset) { index, agent in
                ZStack {
                    Circle().fill(fill)
                    AgentMark(agent: agent, size: size * 0.54, working: active.indices.contains(index) && active[index])
                }.frame(width: size, height: size)
                    .offset(x: CGFloat(index) * step)
            }
        }.frame(width: size + CGFloat(max(0, agents.count - 1)) * step, height: size, alignment: .leading)
    }
}

/// A word in a small capsule: how a review came out, who asked a member, how many wait.
struct TeamBadge: View {
    enum Tone { case neutral, accent, positive, warning }
    let text: String
    var tone: Tone = .neutral
    var icon: String?
    init(_ text: String, tone: Tone = .neutral, icon: String? = nil) { self.text = text; self.tone = tone; self.icon = icon }
    var body: some View {
        let ink: Color = tone == .accent ? PColor.onAccentSoft : tone == .positive ? PColor.positive : tone == .warning ? PColor.warning : PColor.inkMuted
        let bg: Color = tone == .accent ? PColor.accentSoft : tone == .positive ? PColor.positiveSoft : tone == .warning ? PColor.warningSoft : PColor.fillStrong
        HStack(spacing: 3) {
            if let icon { PocketGlyph(icon: icon, size: 12) }
            Text(text).pocketText(PType.caption).lineLimit(1)
        }.foregroundStyle(ink).padding(.horizontal, 7).padding(.vertical, 1).background(bg, in: Capsule())
    }
}

/// A conversation's team in the least room, where the conversation is listed: its members as drops that run into one
/// another, each with its agent's mark, at work while the member is. More than four are the first four.
struct TeamHomeMark: View {
    let room: TeamRoom
    init(room: TeamRoom) { self.room = room }
    var body: some View {
        let shown = Array(room.members.prefix(4))
        let waiting = room.members.contains { $0.status == "waiting" }
        let names = room.members.map(\.name).joined(separator: "、")
        if !shown.isEmpty {
            ZStack(alignment: .leading) {
                ForEach(Array(shown.enumerated()), id: \.offset) { index, member in
                    let active = member.busy && member.status != "waiting"
                    ZStack {
                        Circle().fill(waiting ? PColor.warningSoft : PColor.fillStrong)
                        AgentMark(agent: member.agent, size: 11, working: active)
                    }.frame(width: 20, height: 20).offset(x: CGFloat(index) * 13)
                }
            }.frame(width: CGFloat(shown.count - 1) * 13 + 20, height: 20, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("小组：\(names)")
                .accessibilityValue(teamHomeState(room) ?? "")
        }
    }
}

/// A clock that counts up from `since` by the second, for something under way.
struct TeamElapsed: View {
    let since: Int64
    var color: Color = PColor.inkMuted
    init(since: Int64, color: Color = PColor.inkMuted) { self.since = since; self.color = color }
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(teamElapsedLabel(seconds(context.date))).pocketText(PType.caption).monospacedDigit().foregroundStyle(color).lineLimit(1)
        }
    }
    private func seconds(_ date: Date) -> Int64 { max(0, (Int64(date.timeIntervalSince1970 * 1000) - since) / 1000) }
}

// MARK: - The dock above the composer

/// The conversation's team, above the composer: a drop for the team itself, which opens it, and a capsule for each
/// member, led by the member's own drop. A tap on a member opens it. With nothing under way the members are drawn into
/// the team's own drop and the dock is one small capsule, which a tap opens out again. It opens by itself while anyone
/// is at work or something waits to be decided and folds a moment after, unless the reader folded it while members
/// worked (then it stays folded until they are done).
struct TeamDock: View {
    let room: TeamRoom
    let chat: Chat
    let onOpen: (TeamMember) -> Void
    let onManage: () -> Void
    @State private var choice = ""
    @State private var auto = false
    @State private var began = false
    private var motion = PocketMotionPolicy()
    init(room: TeamRoom, chat: Chat, onOpen: @escaping (TeamMember) -> Void, onManage: @escaping () -> Void) {
        self.room = room
        self.chat = chat
        self.onOpen = onOpen
        self.onManage = onManage
    }
    private struct Drive: Equatable { let live: Bool; let seated: [String]; let id: String }
    private var live: Bool { room.members.contains(where: \.busy) || !room.held.isEmpty }
    private var open: Bool { choice == "open" ? true : choice == "shut" ? false : auto }
    private var fresh: Bool {
        let delta = Int64(Date().timeIntervalSince1970) - room.updatedAt
        return (0...8).contains(delta)
    }
    private var drive: Drive { Drive(live: live, seated: room.members.map(\.name), id: chat.id) }
    private var ground: Color { PColor.fillStrong.opacity(0.75) }
    var body: some View {
        ZStack(alignment: .leading) {
            if open {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        manageButton
                        ForEach(Array(room.members.enumerated()), id: \.offset) { _, member in
                            TeamChip(member: member, ground: ground) { onOpen(member) }
                        }
                        shutButton
                    }.padding(.horizontal, 16)
                }.accessibilityIdentifier("team-strip")
            } else {
                foldedButton.padding(.leading, 16)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .animation(motion.animation(PocketMotion.unfold), value: open)
            .onChange(of: chat.id) { _, _ in
                choice = ""
                auto = live || fresh
            }
            .task(id: drive) {
                let first = !began
                began = true
                if live { withAnimation(motion.animation(PocketMotion.unfold)) { auto = true }; return }
                // What the reader folded while members worked is theirs to fold only until the work is over.
                if choice == "shut" { choice = "" }
                // A team seated a moment ago is shown as it is before it is put away.
                if first && !fresh { return }
                withAnimation(motion.animation(PocketMotion.unfold)) { auto = true }
                do { try await Task.sleep(for: .milliseconds(first ? 6000 : 2600)) } catch { return }
                if !Task.isCancelled { withAnimation(motion.animation(PocketMotion.unfold)) { auto = false } }
            }
    }
    private var manageButton: some View {
        let at = room.working.count
        let busy = room.members.contains(where: \.busy)
        return Button(action: onManage) {
            ZStack {
                Circle().fill(ground)
                PocketGlyph(icon: "Users", size: 16).foregroundStyle(busy ? PColor.ink : PColor.inkMuted)
            }.frame(width: 34, height: 34)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }.buttonStyle(PocketRowButtonStyle())
            .accessibilityLabel("小组")
            .accessibilityValue(at > 0 ? "\(at) 位成员在做" : "都空闲")
            .accessibilityIdentifier("team-manage")
    }
    private var shutButton: some View {
        Button {
            withAnimation(motion.animation(PocketMotion.unfold)) {
                choice = live ? "shut" : ""
                auto = false
            }
        } label: {
            PocketGlyph(icon: "ChevronLeft", size: 16).foregroundStyle(PColor.inkFaint)
                .frame(width: 36, height: 44).contentShape(Rectangle())
        }.buttonStyle(PocketRowButtonStyle())
            .accessibilityLabel("收起小组成员")
            .accessibilityIdentifier("team-shut")
    }
    private var foldedButton: some View {
        let width = 44 + 18 * CGFloat(room.members.count) + 14
        let busy = room.members.contains(where: \.busy)
        return Button {
            withAnimation(motion.animation(PocketMotion.unfold)) { choice = "open" }
        } label: {
            ZStack(alignment: .leading) {
                Capsule().fill(ground)
                ZStack {
                    Circle().fill(PColor.fillStrong)
                    PocketGlyph(icon: "Users", size: 16).foregroundStyle(busy ? PColor.ink : PColor.inkMuted)
                }.frame(width: 34, height: 34).padding(.leading, 5)
                ForEach(Array(room.members.enumerated()), id: \.offset) { index, member in
                    TeamDrop(agent: member.agent, status: member.status, size: 20, well: PColor.surface)
                        .offset(x: 44 + CGFloat(index) * 18)
                }
            }.frame(width: width, height: 44)
                .contentShape(Capsule())
        }.buttonStyle(.plain)
            .accessibilityLabel("展开小组成员")
            .accessibilityValue(teamHomeState(room) ?? "")
            .accessibilityIdentifier("team-unfold")
    }
}

/// A member in the dock: its drop, its name, and what waits for it.
private struct TeamChip: View {
    let member: TeamMember
    let ground: Color
    let onTap: () -> Void
    var body: some View {
        let waiting = member.status == "waiting"
        let failed = member.status == "failed"
        let fill: Color = waiting ? PColor.warningSoft : failed ? PColor.dangerSoft : ground
        let ink: Color = waiting ? PColor.warning : failed ? PColor.onDangerSoft : PColor.ink
        Button(action: onTap) {
            HStack(spacing: 7) {
                TeamDrop(agent: member.agent, status: member.status, size: 26, well: PColor.surface)
                Text(member.name).pocketText(PType.label).foregroundStyle(ink).lineLimit(1).frame(maxWidth: 140, alignment: .leading)
                if failed { PocketGlyph(icon: "ErrorOutline", size: 14).foregroundStyle(ink) }
                else if member.waiting > 0 { Text("+\(member.waiting)").pocketText(PType.caption).foregroundStyle(PColor.inkMuted) }
            }.padding(.leading, 4).padding(.trailing, 12).frame(height: 34)
                .background(fill, in: Capsule())
                .frame(minHeight: 44)
        }.buttonStyle(PocketRowButtonStyle())
            .accessibilityElement(children: .combine)
            .accessibilityLabel(member.name)
            .accessibilityValue(teamStatus(member))
            .accessibilityIdentifier("team-chip:\(member.name)")
    }
}

// MARK: - Rows of a member's turn

/// A row of a member's own conversation, drawn as its own conversation draws it.
struct TeamTranscriptRow: View {
    let row: ConversationRow
    let expanded: Set<String>
    let onExpand: (String) -> Void
    var body: some View {
        if let process = row.processID {
            ConversationProcessHeader(row: row, expanded: expanded.contains(process), toggle: { onExpand(process) })
        } else if row.activity && row.items.count > 1 {
            ConversationActivityGroup(items: row.items, chat: nil)
        } else {
            TimelineRow(item: row.items[0], editable: false, sendAnimations: .android)
        }
    }
}

/// The line a member's drop heads, in the agent's colour, running down its side; while it works a bead runs down the
/// line and back, and a still ring stands round the drop while it waits for the reader.
private struct TeamRail: View {
    let tint: Color
    let running: Bool
    let waiting: Bool
    let nested: Bool
    private var motion = PocketMotionPolicy()
    init(tint: Color, running: Bool, waiting: Bool, nested: Bool) {
        self.tint = tint; self.running = running; self.waiting = waiting; self.nested = nested
    }
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !running || waiting || !motion.allowed)) { clock in
            Canvas { context, size in
                let x: CGFloat = 13
                let top: CGFloat = 32
                let bottom = max(top, size.height - 4)
                let flowing: Double = running && !waiting && motion.allowed ? 1 : 0
                if nested {
                    var branch = Path()
                    let from = x - 18
                    branch.move(to: CGPoint(x: from, y: -8))
                    branch.addCurve(to: CGPoint(x: 1, y: 18), control1: CGPoint(x: from, y: 10), control2: CGPoint(x: from, y: 18))
                    context.stroke(branch, with: .color(tint.opacity(0.4)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                }
                if bottom - top > 4 {
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: top))
                    line.addLine(to: CGPoint(x: x, y: bottom))
                    context.stroke(line, with: .linearGradient(
                        Gradient(colors: [tint.opacity(0.30 + 0.16 * flowing), tint.opacity(0.07 + 0.05 * flowing)]),
                        startPoint: CGPoint(x: x, y: top), endPoint: CGPoint(x: x, y: bottom)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                }
                if waiting {
                    let r: CGFloat = 10
                    context.stroke(Path(ellipseIn: CGRect(x: x - r, y: 18 - r, width: r * 2, height: r * 2)),
                                   with: .color(PColor.warning.opacity(0.72)), lineWidth: 1.3)
                }
                if flowing > 0, bottom - top >= 24 {
                    let leg = 1.6
                    let time = clock.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: leg * 2)
                    let down = time < leg
                    let raw = down ? time / leg : 1 - (time - leg) / leg
                    let eased = raw * raw * (3 - 2 * raw)
                    let y = 18 + (bottom - 18) * CGFloat(eased)
                    let tail = min(38, y - 18)
                    if tail > 0 {
                        var trail = Path()
                        trail.move(to: CGPoint(x: x, y: y - tail))
                        trail.addLine(to: CGPoint(x: x, y: y))
                        context.stroke(trail, with: .linearGradient(Gradient(colors: [tint.opacity(0), tint.opacity(0.55)]),
                                                                    startPoint: CGPoint(x: x, y: y - tail), endPoint: CGPoint(x: x, y: y)),
                                       style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    }
                    context.fill(Path(ellipseIn: CGRect(x: x - 3.6, y: y - 3.6, width: 7.2, height: 7.2)), with: .color(tint.opacity(0.22)))
                    context.fill(Path(ellipseIn: CGRect(x: x - 1.6, y: y - 1.6, width: 3.2, height: 3.2)), with: .color(tint.opacity(0.95)))
                }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Where a round of several begins: the reader's words where they began it, then the members it went to as drops that
/// part from one, with how many are still at it. A tap folds the whole round away under this line and opens it again.
struct TeamRoundHead: View {
    let round: TeamRound
    let lead: String
    let shut: Bool
    let onFold: () -> Void
    let onStop: () -> Void
    init(round: TeamRound, lead: String, shut: Bool, onFold: @escaping () -> Void, onStop: @escaping () -> Void) {
        self.round = round; self.lead = lead; self.shut = shut; self.onFold = onFold; self.onStop = onStop
    }
    var body: some View {
        let members = round.members
        let working = round.working
        let names = members.map(\.name).joined(separator: "、")
        VStack(alignment: .leading, spacing: 0) {
            if let said = round.said {
                TeamTranscriptRow(row: said, expanded: [], onExpand: { _ in }).padding(.top, 16)
            }
            HStack(spacing: 4) {
                Button(action: onFold) {
                    HStack(spacing: 10) {
                        TeamCluster(agents: members.map(\.agent), active: members.map { working.contains($0.name) }, size: 26, step: 19)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(round.by == "lead" ? "\(lead) 派给 \(names)" : names).pocketText(PType.labelSmall).lineLimit(1)
                            Text(stateText).pocketText(PType.caption).foregroundStyle(PColor.inkMuted).lineLimit(1)
                                .accessibilityIdentifier("team-round-state:\(round.id)")
                        }
                        Spacer(minLength: 0)
                        PocketGlyph(icon: "ExpandMore", size: 18).rotationEffect(.degrees(shut ? -90 : 0)).foregroundStyle(PColor.inkMuted)
                    }.padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }.buttonStyle(PocketRowButtonStyle())
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(shut ? "已收起" : "已展开")
                    .accessibilityIdentifier("team-round-fold:\(round.id)")
                if !working.isEmpty {
                    PocketIconButton(icon: "StopCircle", label: "停止这一轮", action: onStop)
                        .accessibilityIdentifier("team-round-stop:\(round.id)")
                }
            }.padding(.top, 10)
        }.accessibilityIdentifier("team-round:\(round.id)")
    }
    private var stateText: String {
        let members = round.members, working = round.working
        if working.isEmpty && shut {
            if let ms = round.elapsedMs { return "\(members.count) 位成员 · 用时 \(teamTook(ms))" }
            return "\(members.count) 位成员"
        }
        if working.isEmpty { return "\(members.count) 位成员" }
        if working.count == members.count { return "\(members.count) 位都在做" }
        return "\(working.count) 位在做，\(members.count - working.count) 位做完了"
    }
}

/// One turn of a member, where it stands in the conversation: the reader's words if it stands alone and they were for
/// it, then who is speaking, then what it did and answered as its own conversation would show it. The member's drop
/// heads a line in the agent's colour that runs down its side, so whose a stretch of the conversation is is seen
/// without reading; while the member works something runs down that line. In brief it shows only what it is at now
/// while under way, and how its answer begins once it is over.
struct TeamBlockView: View {
    let block: TeamBlock
    let expansions: Set<String>
    let onExpand: (String) -> Void
    let onMember: (TeamMember) -> Void
    var round: TeamRound?
    var nested: Bool
    var onStop: ((TeamMember) -> Void)?
    var onOpen: ((TeamMember) -> Void)?
    @State private var wasRunning: Bool
    init(block: TeamBlock, expansions: Set<String>, onExpand: @escaping (String) -> Void, onMember: @escaping (TeamMember) -> Void,
         round: TeamRound? = nil, nested: Bool = false, onStop: ((TeamMember) -> Void)? = nil, onOpen: ((TeamMember) -> Void)? = nil) {
        self.block = block; self.expansions = expansions; self.onExpand = onExpand; self.onMember = onMember
        self.round = round; self.nested = nested; self.onStop = onStop; self.onOpen = onOpen
        _wasRunning = State(initialValue: block.running)
    }
    var body: some View {
        let tint = teamTint(block.member.agent)
        let shut = teamFolded(block, round, expansions)
        let waiting = block.running && block.member.status == "waiting"
        VStack(alignment: .leading, spacing: 0) {
            if round == nil && block.leads, let said = block.said {
                TeamTranscriptRow(row: said, expanded: expansions, onExpand: onExpand).padding(.top, 16)
            }
            VStack(alignment: .leading, spacing: 0) {
                speaker(shut: shut, waiting: waiting)
                if block.review { review() }
                content(shut: shut)
                if block.running {
                    let stop: (() -> Void)? = onStop.map { action -> () -> Void in { action(block.member) } }
                    TeamWorkingLine(block: block, waiting: waiting, onStop: stop)
                }
            }
            .padding(.top, 10)
            .padding(.leading, nested ? 18 : 0)
            .background(alignment: .topLeading) { TeamRail(tint: tint, running: block.running, waiting: waiting, nested: nested) }
            .accessibilityIdentifier("team-rail:\(block.member.name)")
        }.accessibilityIdentifier(block.key)
            .onChange(of: block.running) { _, running in wasRunning = running }
    }
    private func speaker(shut: Bool, waiting: Bool) -> some View {
        let status = waiting ? "waiting" : block.running ? "running" : block.failed ? "failed" : "idle"
        return HStack(spacing: 4) {
            Button { onMember(block.member) } label: {
                HStack(spacing: 8) {
                    TeamDrop(agent: block.member.agent, status: status, size: 26)
                    Text(block.member.name).pocketText(PType.label).lineLimit(1)
                    Text(block.member.agentName).pocketText(PType.caption).foregroundStyle(PColor.inkMuted).lineLimit(1)
                    if let by = block.askedBy, !(round != nil && by == round?.by) { TeamBadge(teamAsker(by)) }
                    Spacer(minLength: 0)
                }.frame(minHeight: 36).contentShape(Rectangle())
            }.buttonStyle(PocketRowButtonStyle())
                .accessibilityElement(children: .combine)
                .accessibilityValue(block.running ? "进行中" : "已完成")
                .accessibilityIdentifier("team-speaker:\(block.member.name)")
            if block.running, let started = block.member.startedAt {
                TeamElapsed(since: started).padding(.horizontal, 4)
            } else if !block.running, let ms = block.elapsedMs, shut || !block.rows.contains(where: { $0.teamKind == .process }) {
                Text(teamTook(ms)).pocketText(PType.caption).foregroundStyle(PColor.inkFaint).lineLimit(1).padding(.horizontal, 4)
            }
            if let onOpen, block.member.begun {
                Button { onOpen(block.member) } label: {
                    PocketGlyph(icon: "ChatBubbleOutline", size: 16).foregroundStyle(PColor.inkFaint)
                        .frame(width: 40, height: 40).contentShape(Rectangle())
                }.buttonStyle(PocketRowButtonStyle())
                    .accessibilityLabel("打开 \(block.member.name) 的对话")
                    .accessibilityIdentifier("team-open:\(block.member.name)")
            }
            Button { teamFold(block, round, expansions, toggle: onExpand) } label: {
                PocketGlyph(icon: "ExpandMore", size: 18).rotationEffect(.degrees(shut ? -90 : 0)).foregroundStyle(PColor.inkFaint)
                    .frame(width: 40, height: 40).contentShape(Rectangle())
            }.buttonStyle(PocketRowButtonStyle())
                .accessibilityLabel(shut ? "展开" : "收起")
                .accessibilityIdentifier("team-fold:\(block.member.name)")
        }.frame(minHeight: 36)
    }
    private func review() -> some View {
        let of = (block.ask?.of ?? []).filter { $0 != "lead" }
        let verdict = block.running ? nil : TeamVerdict.of(block.answer)
        return HStack(spacing: 8) {
            if let verdict {
                let passed = verdict.pass == true
                TeamBadge(verdictText(verdict), tone: passed ? .positive : .warning, icon: passed ? "Check" : "ErrorOutline")
                    .accessibilityIdentifier("team-verdict:\(block.member.name)")
            } else {
                TeamBadge(block.running ? "正在评审" : "评审", tone: .accent, icon: "Checklist")
            }
            Text(of.isEmpty ? "大家的改动" : of.joined(separator: "、") + " 的改动").pocketText(PType.caption).foregroundStyle(PColor.inkMuted).lineLimit(1)
            Spacer(minLength: 0)
        }.padding(.leading, 26).padding(.top, 2).padding(.bottom, 4)
            .accessibilityIdentifier("team-review:\(block.member.name)")
    }
    private func verdictText(_ verdict: TeamVerdict) -> String {
        if verdict.pass == true && verdict.findings == 0 { return "通过" }
        if verdict.pass == true { return "通过，\(verdict.findings) 条意见" }
        if verdict.findings > 0 { return "要改 \(verdict.findings) 处" }
        return "要改"
    }
    @ViewBuilder private func content(shut: Bool) -> some View {
        if block.running {
            rows(shut ? Array(block.rows.suffix(1)) : block.rows)
        } else {
            if !shut {
                rows(block.rows)
            } else if !block.answer.isEmpty {
                Text(teamMarkdownPreview(block.answer)).pocketText(PType.bodySmall).foregroundStyle(PColor.inkMuted).lineLimit(2)
                    .padding(.leading, 26).padding(.top, 2).padding(.bottom, 2).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("team-brief:\(block.member.name)")
            }
            if block.unanswered {
                let failed = block.status == "failed"
                HStack(spacing: 6) {
                    PocketGlyph(icon: failed ? "ErrorOutline" : "StopCircle", size: 14).foregroundStyle(failed ? PColor.danger : PColor.inkMuted)
                    Text(failed ? "没有完成" : "已停止").pocketText(PType.bodySmall).foregroundStyle(failed ? PColor.danger : PColor.inkMuted)
                }.padding(.leading, 26).padding(.top, 6).padding(.bottom, 2)
                    .accessibilityIdentifier("team-ended:\(block.member.name)")
            }
        }
    }
    private func rows(_ shown: [ConversationRow]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(shown) { row in
                TeamTranscriptRow(row: row, expanded: expansions, onExpand: onExpand)
                    .padding(.top, row.teamKind == .answer ? 8 : 2)
                    .accessibilityIdentifier("team-row:\(row.id)")
            }
        }.padding(.leading, 26)
    }
}

/// What a member at work is at now, in one line under its turn: the step under way as that step's own row says it,
/// thinking, answering, or simply at work, and how long that step has gone on. A step that has said nothing new for
/// `TeamStall` is said to have stalled, with a way to stop the member.
struct TeamWorkingLine: View {
    let block: TeamBlock
    let waiting: Bool
    var onStop: (() -> Void)?
    @State private var changed: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    init(block: TeamBlock, waiting: Bool, onStop: (() -> Void)? = nil) {
        self.block = block; self.waiting = waiting; self.onStop = onStop
    }
    private var row: ConversationRow? { block.rows.last }
    private var item: TimelineItem? { row?.items.last }
    private var stamp: String {
        guard let item else { return "" }
        return "\(item.id)|\(item.text.count)|\(item.complete)|\(item.raw["status"].string)"
    }
    private var step: String {
        guard let item, let row, !item.complete, row.teamKind != .answer, item.kind != "reasoning", item.kind != "agentMessage" else { return "" }
        return ConversationPresentation.title(item)
    }
    private var timed: Int64? {
        guard let item, !item.complete else { return nil }
        return teamInt(item.raw["startedAtMs"])
    }
    var body: some View {
        let step = step
        let doing = teamDoing(row, waiting: waiting) { step }
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let clock = Int64(context.date.timeIntervalSince1970 * 1000)
            // The time the step began, where the computer tells it and it is of this turn; the moment the step last changed, otherwise.
            let since = timed ?? 0
            let began: Int64 = since >= 1 && since <= changed ? since : changed
            let quiet = max(0, clock - began)
            let stalled = !waiting && quiet >= TeamStall
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    if waiting {
                        Text(doing).pocketText(PType.bodySmall).foregroundStyle(PColor.warning).lineLimit(1)
                    } else if stalled {
                        PocketGlyph(icon: "ErrorOutline", size: 14).foregroundStyle(PColor.warning)
                        Text(doing).pocketText(PType.bodySmall).foregroundStyle(PColor.warning).lineLimit(1)
                    } else {
                        Text(doing).pocketText(PType.bodySmall).foregroundStyle(PColor.inkMuted).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if !waiting && quiet >= 10_000 {
                        Text(teamTook(quiet)).pocketText(PType.caption).monospacedDigit()
                            .foregroundStyle(stalled ? PColor.warning : PColor.inkFaint).lineLimit(1)
                    }
                }
                if stalled {
                    HStack(spacing: 8) {
                        Text("\(teamTook(quiet))没有新动静，可能卡住了").pocketText(PType.caption).foregroundStyle(PColor.inkMuted).lineLimit(2)
                        Spacer(minLength: 0)
                        if let onStop {
                            Button(action: onStop) {
                                HStack(spacing: 4) {
                                    PocketGlyph(icon: "StopCircle", size: 14)
                                    Text("停止").pocketText(PType.labelSmall)
                                }.foregroundStyle(PColor.danger).frame(minHeight: 32).contentShape(Rectangle())
                            }.buttonStyle(PocketRowButtonStyle())
                                .accessibilityIdentifier("team-stalled-stop:\(block.member.name)")
                        }
                    }.accessibilityIdentifier("team-stalled:\(block.member.name)")
                }
            }.padding(.leading, 26).padding(.top, 6).padding(.bottom, 2)
                .accessibilityValue(stalled ? "可能卡住了" : doing)
                .accessibilityIdentifier("team-working:\(block.member.name)")
        }.onChange(of: stamp) { _, _ in changed = Int64(Date().timeIntervalSince1970 * 1000) }
    }
}

// MARK: - What comes next after a round

/// Something the reader can have done next where a round has come to its end.
struct TeamNext: Identifiable {
    let label: String
    let icon: String
    let tag: String
    let action: () -> Void
    var id: String { tag }
}

/// What can be done next where `round` has ended and nothing has been said since: try again what did not finish, have
/// whoever is there to review look at what was done, have the members a review found fault with put it right, and
/// have the lead sum up what several did.
@MainActor
func teamNext(_ model: PocketModel, room: TeamRoom, round: TeamRound, lead: String) -> [TeamNext] {
    var steps: [TeamNext] = []
    let names = round.members.map(\.name)
    if model.teamOps && !model.teamPending {
        for name in round.failed {
            steps.append(TeamNext(label: "重试 \(name)", icon: "Refresh", tag: "team-next-again:\(name)") {
                model.run("team-again") { try await model.teamAgain(name) }
            })
        }
        if round.review {
            // A review that found something to fix: whose work it was is asked to put it right.
            let verdict = round.blocks.last { $0.review }.flatMap { TeamVerdict.of($0.answer) }
            let reviewed = (round.blocks.first?.ask?.of ?? []).filter { room.member($0) != nil }
            if let verdict, verdict.pass != true || verdict.findings > 0 {
                for name in reviewed {
                    steps.append(TeamNext(label: "让 \(name) 按意见改", icon: "Wrench", tag: "team-next-fix:\(name)") {
                        model.run("team-ask") { try await model.teamAsk([name], "按 \(names.joined(separator: "、")) 的评审意见修改") }
                    })
                }
            }
        } else if round.failed.count < names.count, let reviewer = room.reviewers(of: names).first {
            steps.append(TeamNext(label: "让 \(reviewer.name) 审一下", icon: "Checklist", tag: "team-next-review") {
                model.run("team-ask") { try await model.teamAsk([reviewer.name], teamReviewWords(names), intent: "review", of: names) }
            })
        }
    }
    // The lead was not there for what the reader gave the members directly: it sums up when asked, which is the reader's to send.
    if round.shared && round.by != "lead" && !(model.teamProposals && room.rules.conclude) {
        steps.append(TeamNext(label: "让 \(lead) 汇总", icon: "AutoAwesome", tag: "team-next-sum") {
            model.updateDraft("汇总一下 \(names.joined(separator: "、")) 刚才做的：结果怎样，还差什么。")
        })
    }
    return steps
}

/// Where a round ends: the members' drops run together into one, with how it went and how long it took; and, while
/// nothing has been said since, what can be done next. A round of one says nothing here but what can be done next.
struct TeamRoundTail: View {
    let round: TeamRound
    let next: [TeamNext]
    init(round: TeamRound, next: [TeamNext]) { self.round = round; self.next = next }
    var body: some View {
        let members = round.members
        let failed = round.failed
        VStack(alignment: .leading, spacing: 0) {
            if round.shared {
                HStack(spacing: 10) {
                    TeamResultCluster(count: members.count, ok: failed.isEmpty)
                    Text(resultText).pocketText(PType.caption).foregroundStyle(PColor.inkMuted).lineLimit(2)
                        .accessibilityIdentifier("team-round-result:\(round.id)")
                    Spacer(minLength: 0)
                }.padding(.top, 10).frame(minHeight: 36)
            }
            if !next.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(next) { step in
                            Button(action: step.action) {
                                HStack(spacing: 6) {
                                    PocketGlyph(icon: step.icon, size: 15).foregroundStyle(PColor.inkMuted)
                                    Text(step.label).pocketText(PType.labelSmall).lineLimit(1)
                                }.padding(.leading, 10).padding(.trailing, 13).frame(height: 34)
                                    .background(PColor.fill, in: Capsule())
                            }.buttonStyle(PocketRowButtonStyle())
                                .frame(minHeight: 44)
                                .accessibilityIdentifier(step.tag)
                        }
                    }.padding(.horizontal, 2)
                }.padding(.top, round.shared ? 4 : 10)
            }
        }.accessibilityIdentifier("team-round-end:\(round.id)")
    }
    private var resultText: String {
        let members = round.members, failed = round.failed
        let went: String
        if failed.isEmpty { went = "\(members.count) 位都做完了" }
        else if failed.count == members.count { went = "都没有做完" }
        else { went = failed.joined(separator: "、") + " 没有做完" }
        if let ms = round.elapsedMs { return "\(went) · 用时 \(teamTook(ms))" }
        return went
    }
}

/// The members' drops run together into one, with a tick when all of them finished and a mark when some did not.
private struct TeamResultCluster: View {
    let count: Int
    let ok: Bool
    var body: some View {
        let total = max(1, count)
        let size: CGFloat = 26, step: CGFloat = 19
        ZStack(alignment: .leading) {
            ForEach(Array((0..<total).reversed()), id: \.self) { index in
                ZStack {
                    Circle().fill(index == 0 ? (ok ? PColor.positiveSoft : PColor.warningSoft) : PColor.fillStrong)
                    if index == 0 { PocketGlyph(icon: ok ? "Check" : "ErrorOutline", size: 15).foregroundStyle(ok ? PColor.positive : PColor.warning) }
                }.frame(width: size, height: size).offset(x: CGFloat(index) * step)
            }
        }.frame(width: size + CGFloat(total - 1) * step, height: size, alignment: .leading)
    }
}

/// Where the members a team's lead started hand back to it: their drops run into the lead's, and the lead goes on
/// from what they said. Pocket begins that turn of the lead's; nobody wrote anything, so there is no message to show.
struct TeamConcludeMark: View {
    let room: TeamRoom?
    let lead: String
    let leadAgent: String
    init(room: TeamRoom?, lead: String, leadAgent: String) { self.room = room; self.lead = lead; self.leadAgent = leadAgent }
    /// The lead first, then as many of the members as the cluster holds.
    private var agents: [String] {
        var list: [String] = [leadAgent]
        if let members = room?.members {
            for index in 0..<min(4, max(1, members.count)) { list.append(members[index].agent) }
        }
        return list
    }
    var body: some View {
        HStack(spacing: 10) {
            TeamCluster(agents: agents, size: 26, step: 19)
            Text("成员做完了，交回给 \(lead) 汇总").pocketText(PType.caption).foregroundStyle(PColor.inkMuted).lineLimit(2)
            Spacer(minLength: 0)
        }.padding(.top, 14).frame(minHeight: 36)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("team-conclude")
    }
}

/// What the reader just said to members, on its way to them: the words where a message of theirs stands, and under
/// them one drop that parts into the members they are for. Where none of them could be started it says so and stays,
/// to be said again or taken back to the composer.
struct TeamSendingView: View {
    let outgoing: TeamOutgoing
    let room: TeamRoom?
    var onRetry: () -> Void
    var onForget: () -> Void
    init(outgoing: TeamOutgoing, room: TeamRoom?, onRetry: @escaping () -> Void = {}, onForget: @escaping () -> Void = {}) {
        self.outgoing = outgoing; self.room = room; self.onRetry = onRetry; self.onForget = onForget
    }
    var body: some View {
        let names = outgoing.members.joined(separator: "、")
        let members = outgoing.members.compactMap { room?.member($0) }
        VStack(alignment: .trailing, spacing: 6) {
            Text(outgoing.text).pocketText(PType.body)
                .padding(.horizontal, 16).padding(.vertical, 11)
                .background(PColor.fillStrong, in: RoundedRectangle(cornerRadius: 22))
                .frame(maxWidth: 560, alignment: .trailing)
            if outgoing.failed {
                HStack(spacing: 6) {
                    PocketGlyph(icon: "ErrorOutline", size: 14).foregroundStyle(PColor.danger)
                    Text("没有叫到 \(names)").pocketText(PType.caption).foregroundStyle(PColor.danger)
                    Button(action: onRetry) {
                        HStack(spacing: 4) {
                            PocketGlyph(icon: "Refresh", size: 14)
                            Text("重试").pocketText(PType.labelSmall)
                        }.frame(minHeight: 36).contentShape(Rectangle())
                    }.buttonStyle(PocketRowButtonStyle())
                        .accessibilityIdentifier("team-sending-retry:\(outgoing.id)")
                    PocketIconButton(icon: "Close", label: "收回这条消息", action: onForget)
                        .accessibilityIdentifier("team-sending-forget:\(outgoing.id)")
                }.accessibilityIdentifier("team-sending-failed:\(outgoing.id)")
            } else {
                HStack(spacing: 8) {
                    Text("正在叫 \(names)").pocketText(PType.caption).foregroundStyle(PColor.inkMuted)
                    TeamCluster(agents: members.map(\.agent), active: Array(repeating: true, count: members.count), size: 24, step: 18)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .trailing).padding(.top, 16)
            .accessibilityIdentifier("team-sending:\(outgoing.id)")
    }
}

/// A member the lead would have join: who it is, the agent that would play it, its part and what it would be asked
/// first. It joins as it is, after the reader changed it in the team's sheet, or not at all.
struct TeamProposalCard: View {
    let proposal: TeamProposal
    let lead: String
    var enabled = true
    let onJoin: () -> Void
    let onEdit: () -> Void
    let onDecline: () -> Void
    init(proposal: TeamProposal, lead: String, enabled: Bool = true, onJoin: @escaping () -> Void, onEdit: @escaping () -> Void, onDecline: @escaping () -> Void) {
        self.proposal = proposal; self.lead = lead; self.enabled = enabled; self.onJoin = onJoin; self.onEdit = onEdit; self.onDecline = onDecline
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                TeamDrop(agent: proposal.agent, status: "idle", size: 26)
                Text("\(lead) 想加入 \(proposal.name)").pocketText(PType.labelSmall).lineLimit(1)
                Text([proposal.agentName, proposal.model ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .pocketText(PType.caption).foregroundStyle(PColor.inkFaint).lineLimit(1)
                Spacer(minLength: 0)
            }
            if !proposal.brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(proposal.brief).pocketText(PType.bodySmall).foregroundStyle(PColor.inkMuted).lineLimit(2)
                    .padding(.leading, 34)
            }
            if let task = proposal.task {
                Text("加入后先做：" + task).pocketText(PType.bodySmall).foregroundStyle(PColor.inkMuted).lineLimit(2)
                    .padding(.leading, 34)
            }
            HStack(spacing: 12) {
                Spacer(minLength: 0)
                Button(action: onDecline) { Text("不要").pocketText(PType.labelSmall).frame(minHeight: 36).contentShape(Rectangle()) }
                    .buttonStyle(PocketRowButtonStyle()).disabled(!enabled)
                    .accessibilityIdentifier("team-proposal-decline:\(proposal.id)")
                Button(action: onEdit) { Text("改一下").pocketText(PType.labelSmall).frame(minHeight: 36).contentShape(Rectangle()) }
                    .buttonStyle(PocketRowButtonStyle()).disabled(!enabled)
                    .accessibilityIdentifier("team-proposal-edit:\(proposal.id)")
                Button(action: onJoin) {
                    HStack(spacing: 4) {
                        PocketGlyph(icon: "Add", size: 15)
                        Text("加入").pocketText(PType.labelSmall)
                    }.foregroundStyle(PColor.accent).frame(minHeight: 36).contentShape(Rectangle())
                }.buttonStyle(PocketRowButtonStyle()).disabled(!enabled)
                    .accessibilityIdentifier("team-proposal-join:\(proposal.id)")
            }
        }.padding(.leading, 12).padding(.trailing, 6).padding(.top, 10).padding(.bottom, 4)
            .background(PColor.accentSoft.opacity(0.55), in: RoundedRectangle(cornerRadius: PRadii.card))
            .accessibilityIdentifier("team-proposal:\(proposal.id)")
    }
}
