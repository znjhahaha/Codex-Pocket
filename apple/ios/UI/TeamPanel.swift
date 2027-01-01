import SwiftUI
import PocketCore

/// What the team's sheet is opened on to let a proposed member join changed: this, then the proposal's id.
let TeamProposalPage = "proposal:"

/// TeamPanel.kt: the conversation's team sheet — where a team is seated, the team at a glance, each member's page, and
/// the form a member is added or changed in. Everything here is asked of the computer by this phone: a team is seated,
/// spoken to and steered from the phone.
struct TeamPanel: View {
    @EnvironmentObject private var model: PocketModel
    let initial: String?
    let onDismiss: () -> Void
    @State private var shown: String
    @State private var editing: String?
    @State private var proposing: String?
    @State private var task = ""
    @State private var seating: [TeamRole] = []

    init(initial: String?, onDismiss: @escaping () -> Void) {
        self.initial = initial
        self.onDismiss = onDismiss
        let raw = initial ?? ""
        let fromProposal = raw.hasPrefix(TeamProposalPage)
        _shown = State(initialValue: fromProposal ? "" : raw)
        _proposing = State(initialValue: fromProposal ? String(raw.dropFirst(TeamProposalPage.count)) : nil)
    }

    var body: some View {
        Group {
            if let chat = model.selected { panel(chat: chat) }
        }
    }

    @ViewBuilder private func panel(chat: Chat) -> some View {
        let room = model.teamFor(chat)
        let agents = model.collabAgents()
        let lead = model.agentMark(chat) ?? "Codex"
        let proposal = proposing.flatMap { id in room?.proposed.first { $0.id == id } }
        let members = room?.members.map(\.role) ?? seating
        let page = room?.member(shown)
        let target = editing
        let editedRole: TeamRole? = (target?.isEmpty == false) ? members.first { $0.name == target } : nil
        let proposalKey = "\(proposing ?? "")|\(proposal?.id ?? "")"
        let proposalGone = proposing != nil && room != nil && proposal == nil
        let roleGone = (target?.isEmpty == false) && editedRole == nil
        Group {
            if let proposal {
                // A member the lead proposed, changed here before it joins.
                TeamRoleEditor(initial: proposal.role, taken: members.map(\.name), agents: agents, onCancel: { proposing = nil }, onRemove: nil,
                               doneLabel: "加入小组", task: task, onTask: { task = $0 }) { role in
                    model.run("team-proposal") { try await model.teamProposal(proposal.id, accept: true, role: role, task: task) }
                    proposing = nil
                    shown = role.name
                }.id("proposal:\(proposal.id)")
            } else if target == "" || editedRole != nil {
                // The member being changed, by its name: "" is one being added.
                TeamRoleEditor(initial: editedRole, taken: members.filter { $0.name != target }.map(\.name), agents: agents,
                               onCancel: { editing = nil }, onRemove: editedRole != nil ? {
                    let rest = members.filter { $0.name != target }
                    if room == nil { seating = rest } else {
                        save(rest)
                        if rest.isEmpty { onDismiss() }
                    }
                    shown = ""
                    editing = nil
                } : nil) { role in
                    let next = editedRole != nil ? members.map { old in old.name == target ? role : old } : members + [role]
                    if room == nil { seating = next } else {
                        save(next)
                        shown = role.name
                    }
                    editing = nil
                }.id("edit:\(target ?? ""):\(editedRole?.agent ?? "")")
            } else if let room {
                VStack(spacing: 0) {
                    TeamSwitcher(room: room, shown: shown, canAdd: room.members.count < 8 && model.canTeam(chat),
                                 onSelect: { shown = $0 }, onAdd: { editing = "" })
                    if let member = room.member(shown) {
                        TeamMemberPage(room: room, member: member, lead: lead, onEdit: { editing = member.name }, onDismiss: onDismiss)
                            .id(member.name)
                    } else {
                        TeamOverview(chat: chat, room: room, lead: lead, onMember: { shown = $0 }, onPropose: { proposing = $0 }, onDismiss: onDismiss)
                    }
                }
            } else {
                // Members being seated before there is a team to seat them in.
                TeamSeating(chat: chat, members: seating, agents: agents, onChange: { seating = $0 },
                            onEdit: { at in editing = (at >= 0 && at < seating.count) ? seating[at].name : "" },
                            onDismiss: onDismiss)
            }
        }
        .pocketNavigation(title: "小组", subtitle: target == nil && page == nil ? "在这条对话里用 @ 叫成员干活；不带 @ 的话还是说给 \(lead)" : nil)
        .onChange(of: room?.id, initial: true) { _, _ in seating = [] }
        .onChange(of: proposalKey, initial: true) { _, _ in task = proposal?.task ?? "" }
        .onChange(of: proposalGone, initial: true) { _, gone in if gone { proposing = nil } }
        .onChange(of: roleGone, initial: true) { _, gone in if gone { editing = nil } }
    }

    private func save(_ roles: [TeamRole]) {
        model.run("team-save") { try await model.teamSave(roles) }
    }
}

/// The team in a row: the team itself first, then each member as its drop with its name under it. The one chosen has a
/// drop of the accent behind it.
private struct TeamSwitcher: View {
    let room: TeamRoom
    let shown: String
    let canAdd: Bool
    let onSelect: (String) -> Void
    let onAdd: () -> Void
    var body: some View {
        let names = [""] + room.members.map(\.name)
        let busy = room.members.contains(where: \.busy)
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                        cell(index: index, name: name, busy: busy).id("team-switch-id:\(name)")
                    }
                    if canAdd { addCell.id("team-switch-id:add") }
                }.padding(.horizontal, 12)
            }
            .accessibilityIdentifier("team-switcher")
            .onChange(of: shown) { _, next in
                withAnimation { reader.scrollTo("team-switch-id:\(next)", anchor: .center) }
            }
            .onAppear { reader.scrollTo("team-switch-id:\(shown)", anchor: .center) }
        }
    }
    private func cell(index: Int, name: String, busy: Bool) -> some View {
        let member: TeamMember? = index > 0 && index <= room.members.count ? room.members[index - 1] : nil
        let chosen = name == shown
        let ink: Color = chosen ? PColor.ink : PColor.inkMuted
        let identifier = member == nil ? "team-switch-all" : "team-switch:\(name)"
        return Button { onSelect(name) } label: {
            VStack(spacing: 8) {
                if let member {
                    TeamDrop(agent: member.agent, status: member.status, size: 36)
                } else {
                    ZStack {
                        Circle().fill(PColor.fillStrong)
                        PocketGlyph(icon: "Users", size: 17).foregroundStyle(ink)
                    }.frame(width: 36, height: 36)
                        .overlay {
                            if busy { Circle().strokeBorder(PColor.accent.opacity(0.14), lineWidth: 2).scaleEffect(1.16) }
                        }
                }
                Text(member?.name ?? "总览").pocketText(PType.caption).foregroundStyle(ink).lineLimit(1)
            }.frame(width: 66)
                .padding(.top, 12).padding(.bottom, 8)
                .background(chosen ? PColor.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: PRadii.control))
                .contentShape(RoundedRectangle(cornerRadius: PRadii.control))
        }.buttonStyle(PocketRowButtonStyle())
            .accessibilityAddTraits(chosen ? [.isSelected] : [])
            .accessibilityValue(member.map { teamStatus($0) } ?? "")
            .accessibilityIdentifier(identifier)
    }
    private var addCell: some View {
        Button(action: onAdd) {
            VStack(spacing: 8) {
                ZStack {
                    Circle().fill(PColor.fill)
                    PocketGlyph(icon: "Add", size: 17).foregroundStyle(PColor.inkMuted)
                }.frame(width: 36, height: 36)
                Text("添加").pocketText(PType.caption).foregroundStyle(PColor.inkMuted).lineLimit(1)
            }.frame(width: 66).padding(.top, 12).padding(.bottom, 8).contentShape(Rectangle())
        }.buttonStyle(PocketRowButtonStyle()).accessibilityIdentifier("team-add")
    }
}

/// A small title over a group of the sheet's rows.
private struct TeamHeading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).pocketText(PType.labelSmall).foregroundStyle(PColor.inkMuted)
            .padding(.leading, 4).padding(.top, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A scrollable page of the sheet, with the Pocket controls every row in it expects. `measured` lets a sheet wrap its
/// content; a page under the switcher fills the sheet it was given instead.
private struct TeamPage<Content: View>: View {
    var spacing: CGFloat = 10
    var top: CGFloat = 6
    var measured = true
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) { content }
                .padding(.horizontal, 16).padding(.top, top).padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(TeamMeasured(measured: measured))
        }.scrollDismissesKeyboard(.interactively)
            .foregroundStyle(PColor.ink).tint(PColor.accent)
            .buttonStyle(PocketRowButtonStyle()).toggleStyle(PocketToggleStyle()).textFieldStyle(PocketTextFieldStyle())
    }
}

private struct TeamMeasured: ViewModifier {
    let measured: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if measured { content.pocketSheetContent() } else { content }
    }
}

/// The team at a glance: each member and what it is at, what was asked and not started, the rules, and what is done
/// with the team as a whole.
private struct TeamOverview: View {
    @EnvironmentObject private var model: PocketModel
    let chat: Chat
    let room: TeamRoom
    let lead: String
    let onMember: (String) -> Void
    let onPropose: (String) -> Void
    let onDismiss: () -> Void
    @State private var keeping = false
    @State private var leaving = false
    @State private var keepName = ""

    init(chat: Chat, room: TeamRoom, lead: String, onMember: @escaping (String) -> Void, onPropose: @escaping (String) -> Void, onDismiss: @escaping () -> Void) {
        self.chat = chat; self.room = room; self.lead = lead
        self.onMember = onMember; self.onPropose = onPropose; self.onDismiss = onDismiss
    }

    var body: some View {
        TeamPage(spacing: 8, top: 6, measured: false) {
            VStack(spacing: 2) {
                ForEach(room.members, id: \.name) { member in memberRow(member) }
            }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
                .background(PColor.sunken, in: RoundedRectangle(cornerRadius: PRadii.card))
            if room.working.count > 1 {
                Button { stop(nil) } label: {
                    HStack(spacing: 5) { PocketGlyph(icon: "StopCircle", size: 16); Text("全部停止") }
                }.buttonStyle(PocketButtonStyle(kind: .secondary)).frame(maxWidth: .infinity)
                    .accessibilityIdentifier("team-stop-all")
            }
            if model.teamProposals && !room.proposed.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    TeamHeading("\(lead) 提议加入")
                    ForEach(room.proposed) { proposal in
                        TeamProposalCard(proposal: proposal, lead: lead, enabled: model.canTeam(chat) && room.members.count < 8,
                                         onJoin: { propose(proposal.id, accept: true) }, onEdit: { onPropose(proposal.id) },
                                         onDecline: { propose(proposal.id, accept: false) })
                    }
                }
            }
            if !room.held.isEmpty { heldSection }
            if room.notice == "chain_limit" && room.held.isEmpty {
                Text("成员之间已经接力到了上限，接下来叫谁由你来定").pocketText(PType.caption).foregroundStyle(PColor.inkMuted)
                    .padding(.horizontal, 4).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("team-notice")
            }
            if model.teamOps { TeamRulesCard(room: room, lead: lead, enabled: model.canTeam(chat)) }
            if keeping { keepRow }
            HStack(spacing: 8) {
                if !keeping {
                    Button { keeping = true } label: {
                        HStack(spacing: 5) { PocketGlyph(icon: "Inventory2", size: 15); Text("存为常用小组").pocketText(PType.labelSmall) }
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(PocketRowButtonStyle()).accessibilityIdentifier("team-keep")
                }
                Spacer(minLength: 0)
                Button { leaving = true } label: {
                    Text("解散小组").pocketText(PType.labelSmall).foregroundStyle(PColor.danger).frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(PocketRowButtonStyle()).disabled(!model.canTeam(chat))
                    .accessibilityIdentifier("team-leave")
            }
        }
        .accessibilityIdentifier("team-sheet")
        .pocketDialog("解散这个小组？", isPresented: $leaving, confirm: "解散",
                      message: "这条对话回到只有 \(lead)。成员说过的话还在各自的对话里。", destructive: true) {
            model.run("team-save") { try await model.teamSave([]) }
            onDismiss()
        }
    }

    private func memberRow(_ member: TeamMember) -> some View {
        HStack(spacing: 12) {
            Button { onMember(member.name) } label: {
                HStack(spacing: 12) {
                    TeamDrop(agent: member.agent, status: member.status, size: 38)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(member.name).pocketText(PType.label).lineLimit(1)
                            Text(member.agentName).pocketText(PType.caption).foregroundStyle(PColor.inkFaint).lineLimit(1)
                            if member.waiting > 0 { TeamBadge("+\(member.waiting)") }
                            Spacer(minLength: 0)
                        }
                        TeamDoing(member: member, lead: lead)
                    }
                }.padding(.leading, 8).padding(.vertical, 8).frame(minHeight: 64).frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(PocketRowButtonStyle())
                .accessibilityIdentifier("team-role:\(member.name)")
            if member.busy {
                if let started = member.startedAt { TeamElapsed(since: started) }
                PocketIconButton(icon: "StopCircle", label: "停止 \(member.name)", action: { stop(member.name) })
                    .accessibilityIdentifier("team-lane-stop:\(member.name)")
            } else {
                PocketGlyph(icon: "ChevronRight", size: 16).foregroundStyle(PColor.inkFaint).padding(.trailing, 12)
            }
        }.padding(.trailing, 2)
    }

    private var heldSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            TeamHeading("等你决定")
            ForEach(room.held) { held in
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(teamWho(held.by, lead)) 想叫 \(held.to)").pocketText(PType.labelSmall).lineLimit(1)
                    Text(held.text).pocketText(PType.bodySmall).foregroundStyle(PColor.inkMuted).lineLimit(3).padding(.top, 2)
                    HStack(spacing: 8) {
                        Text(teamHeldReason(held.reason)).pocketText(PType.caption).foregroundStyle(PColor.inkFaint).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button { heldAction(held.id, start: false) } label: {
                            Text("不用").pocketText(PType.labelSmall).frame(minHeight: 36).contentShape(Rectangle())
                        }.buttonStyle(PocketRowButtonStyle()).accessibilityIdentifier("team-held-drop:\(held.id)")
                        Button { heldAction(held.id, start: true) } label: {
                            HStack(spacing: 4) {
                                PocketGlyph(icon: "Play", size: 14)
                                Text("让它去").pocketText(PType.labelSmall)
                            }.foregroundStyle(PColor.accent).frame(minHeight: 36).contentShape(Rectangle())
                        }.buttonStyle(PocketRowButtonStyle()).accessibilityIdentifier("team-held-start:\(held.id)")
                    }
                }.padding(.leading, 12).padding(.trailing, 6).padding(.top, 10).padding(.bottom, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PColor.warningSoft.opacity(0.5), in: RoundedRectangle(cornerRadius: PRadii.control))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("team-held:\(held.id)")
            }
        }
    }

    private var keepRow: some View {
        HStack(spacing: 8) {
            TextField("给这个小组起个名字", text: $keepName)
                .pocketTextField()
                .onChange(of: keepName) { _, value in if value.count > 40 { keepName = String(value.prefix(40)) } }
                .accessibilityIdentifier("team-keep-name")
            Button("存下") {
                let name = keepName.trimmingCharacters(in: .whitespacesAndNewlines)
                keepTemplate(name)
                keeping = false
                keepName = ""
            }.buttonStyle(PocketButtonStyle(kind: .secondary))
                .disabled(keepName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("team-keep-save")
        }.padding(.top, 4)
    }

    private func stop(_ name: String?) {
        model.run("team-stop") { try await model.teamStop(member: name) }
    }
    private func heldAction(_ id: String, start: Bool) {
        model.run("team-held") { try await model.teamHeld(id: id, start: start) }
    }
    private func propose(_ id: String, accept: Bool) {
        model.run("team-proposal") { try await model.teamProposal(id, accept: accept) }
    }
    private func keepTemplate(_ name: String) {
        let cwd = chat.cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        model.run("team-keep") { try await model.teamTemplateSave(name: name, roles: room.members.map(\.role), cwd: cwd.isEmpty ? nil : cwd) }
    }
}

/// What a member is at, in a line or two: what it was asked while it works, why it stands still, or what it last said.
private struct TeamDoing: View {
    let member: TeamMember
    let lead: String
    private struct Said { let words: String; let ink: Color; let own: Bool }
    private var said: Said {
        if member.status == "failed" { return Said(words: teamFailure(member) ?? "没有启动", ink: PColor.danger, own: false) }
        if member.status == "waiting" { return Said(words: "等你确认一步操作", ink: PColor.warning, own: false) }
        if member.busy {
            if let text = member.asked?.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return Said(words: text, ink: PColor.inkMuted, own: true)
            }
            return Said(words: teamStatus(member), ink: PColor.inkMuted, own: false)
        }
        if let last = member.said { return Said(words: last.text, ink: PColor.inkMuted, own: true) }
        if !member.begun {
            let first = member.brief.components(separatedBy: .newlines).first ?? ""
            let blank = member.brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return Said(words: !first.trimmingCharacters(in: .whitespaces).isEmpty ? first : "还没有叫过它", ink: PColor.inkFaint, own: !blank)
        }
        return Said(words: "空闲", ink: PColor.inkFaint, own: false)
    }
    var body: some View {
        let value = said
        Text(value.own ? teamCollapsedLines(value.words) : value.words)
            .pocketText(PType.bodySmall).foregroundStyle(value.ink).lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A line of someone's own words without their line breaks.
func teamCollapsedLines(_ text: String) -> String {
    text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
}

/// The rules a team works by. Each is kept on the computer the moment it is changed.
private struct TeamRulesCard: View {
    @EnvironmentObject private var model: PocketModel
    let room: TeamRoom
    let lead: String
    let enabled: Bool
    @State private var rules = TeamRules()

    init(room: TeamRoom, lead: String, enabled: Bool) {
        self.room = room; self.lead = lead; self.enabled = enabled
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TeamHeading("规则")
            VStack(spacing: 0) {
                TeamRule(title: "\(lead) 可以派活", note: "它在回答里 @ 哪个成员，哪个成员就开工", on: rules.delegate, enabled: enabled, tag: "team-rule-delegate") { value in
                    set(TeamRules(delegate: value, relay: rules.relay, conclude: rules.conclude, depth: rules.depth))
                }
                TeamRule(title: "成员可以互相叫", note: "一个成员需要另一个帮忙时，直接叫它", on: rules.relay, enabled: enabled, tag: "team-rule-relay") { value in
                    set(TeamRules(delegate: rules.delegate, relay: value, conclude: rules.conclude, depth: rules.depth))
                }
                TeamRule(title: "做完后回到 \(lead)", note: "它派出去的活都做完后，自动回来汇总", on: rules.conclude, enabled: enabled, tag: "team-rule-conclude") { value in
                    set(TeamRules(delegate: rules.delegate, relay: rules.relay, conclude: value, depth: rules.depth))
                }
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("最多接力几层").pocketText(PType.label)
                        Text("从你说一句话起，活最多被转手几次").pocketText(PType.caption).foregroundStyle(PColor.inkMuted)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    TeamDepth(depth: rules.depth, enabled: enabled) { value in
                        set(TeamRules(delegate: rules.delegate, relay: rules.relay, conclude: rules.conclude, depth: value))
                    }
                }.padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 6).frame(minHeight: 56)
            }.padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
                .background(PColor.sunken, in: RoundedRectangle(cornerRadius: PRadii.card))
                .accessibilityIdentifier("team-rules")
        }
        .onChange(of: room.rules, initial: true) { _, next in rules = next }
    }

    /// What was just chosen is shown at once; the computer's answer then says the same, or puts it back.
    private func set(_ next: TeamRules) {
        rules = next
        model.run("team-rules") {
            do {
                try await model.teamRules(next)
                if let latest = model.teamFor()?.rules { rules = latest }
            } catch {
                rules = model.teamFor()?.rules ?? room.rules
                throw error
            }
        }
    }
}

private struct TeamRule: View {
    let title: String
    let note: String
    let on: Bool
    let enabled: Bool
    let tag: String
    let onChange: (Bool) -> Void
    var body: some View {
        Toggle(isOn: Binding(get: { on }, set: { onChange($0) })) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).pocketText(PType.label)
                Text(note).pocketText(PType.caption).foregroundStyle(PColor.inkMuted)
            }
        }.toggleStyle(PocketToggleStyle())
            .disabled(!enabled)
            .frame(minHeight: 56)
            .accessibilityIdentifier(tag)
    }
}

/// One, two or three: a choice whose mark flows to the number chosen.
private struct TeamDepth: View {
    let depth: Int
    let enabled: Bool
    let onDepth: (Int) -> Void
    @State private var selection: Int
    init(depth: Int, enabled: Bool, onDepth: @escaping (Int) -> Void) {
        self.depth = depth; self.enabled = enabled; self.onDepth = onDepth
        _selection = State(initialValue: min(2, max(0, depth - 1)))
    }
    var body: some View {
        PocketSlideRow(selection: $selection, count: 3, height: 44, radius: 22, tint: PColor.surface,
                       identifiers: ["team-depth:1", "team-depth:2", "team-depth:3"]) { index, selected in
            Text("\(index + 1)").pocketText(PType.label).foregroundStyle(selected ? PColor.ink : PColor.inkMuted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("\(index + 1) 层")
        }.frame(width: 132, height: 44)
            .background(PColor.fill, in: Capsule())
            .disabled(!enabled)
            .accessibilityIdentifier("team-depth")
            .onChange(of: selection) { _, next in if next + 1 != depth { onDepth(next + 1) } }
            .onChange(of: depth) { _, next in
                let want = min(2, max(0, next - 1))
                if want != selection { selection = want }
            }
    }
}

/// All there is to say and do about one member: the agent that plays it and how it stands, what it is at and what it
/// last said, what waits for it, its part, and what the reader can have done.
private struct TeamMemberPage: View {
    @EnvironmentObject private var model: PocketModel
    let room: TeamRoom
    let member: TeamMember
    let lead: String
    let onEdit: () -> Void
    let onDismiss: () -> Void
    @State private var resetting = false

    init(room: TeamRoom, member: TeamMember, lead: String, onEdit: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.room = room; self.member = member; self.lead = lead; self.onEdit = onEdit; self.onDismiss = onDismiss
    }

    var body: some View {
        TeamPage(spacing: 10, top: 6, measured: false) {
            header
            if let failure = teamFailure(member) {
                Text(failure).pocketText(PType.bodySmall).foregroundStyle(PColor.danger)
                    .padding(.horizontal, 4).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("team-member-failure")
            }
            if member.status == "waiting" {
                Text("\(member.name) 在等你确认一步操作，回到对话里就能看到。").pocketText(PType.bodySmall).foregroundStyle(PColor.warning)
                    .padding(.horizontal, 4).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                if member.busy {
                    Button { stop() } label: {
                        HStack(spacing: 5) { PocketGlyph(icon: "StopCircle", size: 16); Text("停止") }
                    }.buttonStyle(PocketButtonStyle(kind: .secondary)).frame(maxWidth: .infinity)
                        .accessibilityIdentifier("team-member-stop")
                } else if model.teamOps && member.asked != nil {
                    Button { again() } label: {
                        HStack(spacing: 5) { PocketGlyph(icon: "Refresh", size: 16); Text(member.status == "failed" ? "重试" : "再做一次") }
                    }.buttonStyle(PocketButtonStyle(kind: .secondary)).frame(maxWidth: .infinity)
                        .disabled(!model.online)
                        .accessibilityIdentifier("team-member-again")
                }
                Button { mention(); onDismiss() } label: {
                    HStack(spacing: 5) { PocketGlyph(icon: "AlternateEmail", size: 16); Text("叫 \(member.name)") }
                }.buttonStyle(PocketButtonStyle(kind: .primary)).frame(maxWidth: .infinity)
                    .accessibilityIdentifier("team-member-mention")
            }
            TeamModelRow(agent: member.agent, member: member, current: member.model, tag: "team-member-model") { picked in
                if picked != member.model {
                    save(room.members.map { $0.name == member.name ? TeamRole(name: $0.name, agent: $0.agent, model: picked, brief: $0.brief) : $0.role })
                }
            }
            if let asked = member.asked, !asked.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                TeamNote(title: member.busy ? "\(teamWho(asked.by, lead)) 让它做" : "上次 \(teamWho(asked.by, lead)) 让它做",
                         text: asked.text, tag: "team-member-asked", badge: asked.review ? "评审" : nil)
            }
            if let last = member.said { TeamNote(title: "它上次说", text: last.text, tag: "team-member-said") }
            if !member.queued.isEmpty { queuedSection }
            partCard
            actionsCard
        }
        .accessibilityIdentifier("team-member")
        .pocketDialog("给 \(member.name) 换一个新对话？", isPresented: $resetting, confirm: "换新对话",
                      message: "它现在的对话会归档。下次叫它时，Pocket 会把小组里说过的话从头告诉它。") {
            reset()
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            TeamDrop(agent: member.agent, status: member.status, size: 52)
            VStack(alignment: .leading, spacing: 0) {
                Text(member.name).pocketText(PType.title).lineLimit(1)
                HStack(spacing: 6) {
                    Text(member.agentName).pocketText(PType.caption).foregroundStyle(PColor.inkMuted).lineLimit(1)
                    Text("·").pocketText(PType.caption).foregroundStyle(PColor.inkFaint)
                    Text(teamStatus(member)).pocketText(PType.caption).foregroundStyle(statusColor)
                        .accessibilityIdentifier("team-member-status")
                    Spacer(minLength: 0)
                }
            }
            if member.busy, let started = member.startedAt { TeamElapsed(since: started) }
        }.padding(.horizontal, 4)
    }

    private var statusColor: Color {
        switch member.status {
        case "waiting": return PColor.warning
        case "failed": return PColor.danger
        case "idle": return PColor.inkMuted
        default: return PColor.positive
        }
    }

    private var queuedSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                TeamHeading("排着队的 \(member.queued.count) 件")
                if member.queued.count > 1 {
                    Button { unqueue(nil) } label: {
                        Text("都不做了").pocketText(PType.labelSmall).frame(minHeight: 36).contentShape(Rectangle())
                    }.buttonStyle(PocketRowButtonStyle()).accessibilityIdentifier("team-queue-clear")
                }
            }
            VStack(spacing: 0) {
                ForEach(member.queued) { queued in
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(teamCollapsedLines(queued.text)).pocketText(PType.bodySmall).lineLimit(2)
                            Text("\(teamWho(queued.by, lead)) 叫的").pocketText(PType.caption).foregroundStyle(PColor.inkFaint).lineLimit(1)
                        }.padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                        PocketIconButton(icon: "Close", label: "不做这一件", action: { unqueue(queued.id) })
                            .accessibilityIdentifier("team-queued-drop:\(queued.id)")
                    }.padding(.leading, 12).frame(minHeight: 48)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("team-queued:\(queued.id)")
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .background(PColor.sunken, in: RoundedRectangle(cornerRadius: PRadii.control))
        }
    }

    private var partCard: some View {
        let blank = member.brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Button { if model.canTeam() { onEdit() } } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("分工").pocketText(PType.labelSmall).foregroundStyle(PColor.inkMuted).frame(maxWidth: .infinity, alignment: .leading)
                    PocketGlyph(icon: "Edit", size: 14).foregroundStyle(PColor.inkFaint)
                }
                Text(blank ? "还没有写。写上它负责什么、不碰什么，每次叫它时都会告诉它。" : member.brief)
                    .pocketText(PType.bodySmall)
                    .foregroundStyle(blank ? PColor.inkFaint : PColor.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("team-member-brief")
            }.padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                .background(PColor.sunken, in: RoundedRectangle(cornerRadius: PRadii.control))
                .contentShape(RoundedRectangle(cornerRadius: PRadii.control))
        }.buttonStyle(PocketRowButtonStyle())
            .disabled(!model.canTeam())
            .accessibilityIdentifier("team-member-part")
    }

    private var reviewer: TeamMember? {
        member.reviews ? member : room.reviewers(of: [member.name]).first
    }

    private var actionsCard: some View {
        VStack(spacing: 2) {
            if model.teamOps && room.members.count > 1 {
                if member.reviews {
                    Button { review(member.name, []); onDismiss() } label: {
                        PRow(title: "让 \(member.name) 评审大家的改动", subtitle: "只看不改，按严重程度列出问题", icon: "Checklist")
                    }.disabled(!(model.online && !model.teamPending))
                        .accessibilityIdentifier("team-member-review")
                } else if let reviewer {
                    Button { review(reviewer.name, [member.name]); onDismiss() } label: {
                        PRow(title: "请 \(reviewer.name) 评审它的改动", subtitle: "只看不改，按严重程度列出问题", icon: "Checklist")
                    }.disabled(!(model.online && !model.teamPending && member.begun))
                        .accessibilityIdentifier("team-member-review")
                }
            }
            Button { open(); onDismiss() } label: {
                PRow(title: "单独打开它的对话", subtitle: "它做过的每一步都在那里", icon: "ArrowForward")
            }.disabled(!member.begun)
                .accessibilityIdentifier("team-member-open")
            if model.teamOps {
                Button { resetting = true } label: {
                    PRow(title: "换一个新对话", subtitle: "它放下之前的上下文，下次叫它时从头告诉它", icon: "Refresh")
                }.disabled(!(member.begun && !member.busy && model.online))
                    .accessibilityIdentifier("team-member-reset")
            }
        }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
            .background(PColor.sunken, in: RoundedRectangle(cornerRadius: PRadii.card))
    }

    private func stop() { model.run("team-stop") { try await model.teamStop(member: member.name) } }
    private func again() { model.run("team-again") { try await model.teamAgain(member.name) } }
    private func unqueue(_ id: String?) { model.run("team-unqueue") { try await model.teamUnqueue(member.name, id: id) } }
    private func reset() { model.run("team-reset") { try await model.teamReset(member.name) } }
    private func review(_ who: String, _ of: [String]) {
        model.run("team-ask") { try await model.teamAsk([who], teamReviewWords(of), intent: "review", of: of) }
    }
    private func open() { model.run("open-collab") { await model.openMember(member) } }
    private func save(_ roles: [TeamRole]) { model.run("team-save") { try await model.teamSave(roles) } }
    /// Puts the member's name into the message being written, where the message does not name it already.
    private func mention() {
        let draft = model.draft
        if TeamMentions.addressed(draft, names: [member.name]).isEmpty { model.updateDraft("@\(member.name) \(draft)") }
    }
}

/// Something said, under who said it: a few lines that open in full at a tap.
private struct TeamNote: View {
    let title: String
    let text: String
    let tag: String
    var badge: String? = nil
    @State private var open = false
    init(title: String, text: String, tag: String, badge: String? = nil) {
        self.title = title; self.text = text; self.tag = tag; self.badge = badge
    }
    var body: some View {
        Button { open.toggle() } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(title).pocketText(PType.labelSmall).foregroundStyle(PColor.inkMuted).lineLimit(1)
                    if let badge { TeamBadge(badge, tone: .accent) }
                    Spacer(minLength: 0)
                }
                Text(text).pocketText(PType.bodySmall).lineLimit(open ? nil : 4).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                .background(PColor.sunken, in: RoundedRectangle(cornerRadius: PRadii.control))
                .contentShape(RoundedRectangle(cornerRadius: PRadii.control))
        }.buttonStyle(PocketRowButtonStyle())
            .accessibilityIdentifier(tag)
    }
}

/// A capsule that adds or takes away a part, or picks a part's own name.
private struct TeamPill: View {
    let title: String
    let on: Bool
    var icon: String? = nil
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon { PocketGlyph(icon: icon, size: 14) }
                Text(title).pocketText(PType.labelSmall).lineLimit(1)
            }.foregroundStyle(on ? PColor.onAccentSoft : PColor.ink)
                .padding(.horizontal, 12).frame(height: 34)
                .background(on ? PColor.accentSoft : PColor.fill, in: Capsule())
                .frame(minHeight: 44)
        }.buttonStyle(PocketRowButtonStyle())
            .accessibilityAddTraits(on ? [.isSelected] : [])
    }
}

/// Whether `a` and `b` are the same directory or one is within the other.
private func teamSameFolder(_ a: String, _ b: String) -> Bool {
    let left = a.hasSuffix("/") ? String(a.dropLast()) : a
    let right = b.hasSuffix("/") ? String(b.dropLast()) : b
    if left.isEmpty || right.isEmpty { return false }
    return left == right || left.hasPrefix(right + "/") || right.hasPrefix(left + "/")
}

/// Why a team cannot be seated in `chat` just now, where it cannot.
@MainActor private func teamSeatReason(_ model: PocketModel, _ chat: Chat) -> String? {
    if model.canTeam(chat) { return nil }
    if !model.online { return "连接电脑后可用" }
    if model.teamPending { return "正在保存" }
    return "这条对话现在不能带小组"
}

/// A team being seated in a conversation that has none: the parts a team often has, added and taken away at a tap; a
/// team kept on the computer taken as it is; or a member named freely. Nothing is begun by seating someone: a member
/// starts the first time it is addressed.
private struct TeamSeating: View {
    @EnvironmentObject private var model: PocketModel
    let chat: Chat
    let members: [TeamRole]
    let agents: [CollabAgent]
    let onChange: ([TeamRole]) -> Void
    let onEdit: (Int) -> Void
    let onDismiss: () -> Void

    /// Whoever does most of the work here plays a part first; the reader changes it by a tap on the member.
    private var usual: String { agents.first { $0.id == chat.agent }?.id ?? agents.first?.id ?? CodingAgents.codex }

    var body: some View {
        let reason = teamSeatReason(model, chat)
        TeamPage(spacing: 12, top: 6) {
            pool
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(teamPresets, id: \.name) { preset in
                        let seated = members.contains { $0.name == preset.name }
                        TeamPill(title: preset.name, on: seated, icon: seated ? "Check" : "Add") {
                            if seated { onChange(members.filter { $0.name != preset.name }) }
                            else if members.count < 8 { onChange(members + [TeamRole(name: preset.name, agent: usual, model: nil, brief: preset.brief)]) }
                        }.accessibilityIdentifier("team-quick:\(preset.name)")
                    }
                    if members.count < 8 {
                        TeamPill(title: "自己起名", on: false, icon: "Edit") { onEdit(-1) }.accessibilityIdentifier("team-add")
                    }
                }
            }
            if !kept.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    TeamHeading("常用小组")
                    ForEach(kept) { template in
                        HStack(spacing: 0) {
                            Button { onChange(template.roles) } label: {
                                PRow(title: template.name, subtitle: template.roles.map(\.name).joined(separator: "、"), icon: "Users")
                            }.accessibilityIdentifier("team-template:\(template.id)")
                            PocketIconButton(icon: "DeleteOutline", label: "删除常用小组 \(template.name)", action: { forget(template.id) })
                        }
                    }
                }
            }
            if let reason, !members.isEmpty {
                Text(reason).pocketText(PType.caption).foregroundStyle(PColor.inkMuted).padding(.horizontal, 4)
            }
            // Saved, the sheet has done its part: the members stand above the composer, ready to be addressed.
            Button { save() } label: {
                HStack(spacing: 8) {
                    if model.teamPending { QuietWorking() }
                    Text("开始")
                }.frame(maxWidth: .infinity)
            }.buttonStyle(PocketButtonStyle(kind: .primary)).frame(maxWidth: .infinity)
                .disabled(members.isEmpty || reason != nil)
                .accessibilityIdentifier("team-save")
        }
        .accessibilityIdentifier("team-sheet")
    }

    /// The pool: who is in so far.
    private var pool: some View {
        ZStack {
            if members.isEmpty {
                Text("比如前端、后端、测试，各由一个 Agent 来做").pocketText(PType.bodySmall).foregroundStyle(PColor.inkMuted).padding(20)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(Array(members.enumerated()), id: \.element.name) { index, role in
                            Button { onEdit(index) } label: {
                                VStack(spacing: 6) {
                                    TeamDrop(agent: role.agent, status: "idle", size: 44, well: PColor.fillStrong)
                                    Text(role.name).pocketText(PType.labelSmall).lineLimit(1)
                                    Text(agents.first { $0.id == role.agent }?.name ?? CodingAgents.displayName(role.agent))
                                        .pocketText(PType.caption).foregroundStyle(PColor.inkFaint).lineLimit(1)
                                }.frame(width: 72).padding(.vertical, 6).contentShape(Rectangle())
                            }.buttonStyle(PocketRowButtonStyle())
                                .accessibilityIdentifier("team-role:\(role.name)")
                        }
                    }.padding(.horizontal, 8).padding(.vertical, 10)
                }
            }
        }.frame(maxWidth: .infinity, minHeight: 92)
            .background(PColor.sunken, in: RoundedRectangle(cornerRadius: PRadii.card))
    }

    /// Teams kept on the computer: one of this project first, then the rest.
    private var kept: [TeamTemplate] {
        let home = chat.cwd
        return model.teamTemplates.enumerated().sorted { a, b in
            let af = a.element.cwd != nil && teamSameFolder(a.element.cwd ?? "", home)
            let bf = b.element.cwd != nil && teamSameFolder(b.element.cwd ?? "", home)
            if af != bf { return af }
            return a.offset < b.offset
        }.map(\.element)
    }

    private func save() {
        model.run("team-save") { try await model.teamSave(members) }
        onDismiss()
    }
    private func forget(_ id: String) {
        model.run("team-forget") { try await model.teamTemplateDelete(id) }
    }
}

/// Only opening the menu asks the computer for a catalog. A role with no pin leaves the thread's own model alone.
private struct TeamModelRow: View {
    @EnvironmentObject private var model: PocketModel
    let agent: String
    let member: TeamMember?
    let current: String?
    let tag: String
    let choose: (String?) -> Void
    @State private var open = false

    init(agent: String, member: TeamMember?, current: String?, tag: String, choose: @escaping (String?) -> Void) {
        self.agent = agent; self.member = member; self.current = current; self.tag = tag; self.choose = choose
    }

    var body: some View {
        let supported = model.capabilities.contains(Team.modelsCapability)
        if supported || current != nil {
            let enabled = supported && model.canTeam()
            let follow = member?.begun == true ? "跟随对话" : "默认模型"
            let note = !model.online ? "连接电脑后可选择模型" : !supported ? "电脑端 Pocket 需要更新" : (current ?? follow)
            Button { open = true } label: {
                PRow(title: "对话模型", subtitle: note, icon: "Tune", chevron: false)
            }.buttonStyle(PocketRowButtonStyle())
                .background(PColor.sunken, in: RoundedRectangle(cornerRadius: PRadii.control))
                .disabled(!enabled)
                .accessibilityIdentifier(tag)
                .pocketSheet(isPresented: $open, fraction: 0.7) {
                    NavigationStack {
                        TeamModelMenu(agent: agent, member: member, current: current) { picked in
                            open = false
                            choose(picked)
                        }.pocketNavigation(title: "对话模型")
                    }
                }
        }
    }
}

/// The models an agent offers a member: the conversation's own, or one named for the turns to come.
private struct TeamModelMenu: View {
    @EnvironmentObject private var model: PocketModel
    let agent: String
    let member: TeamMember?
    let current: String?
    let onPick: (String?) -> Void
    @State private var attempt = 0
    @State private var choices: [NativeModel]? = nil
    @State private var failure: String? = nil

    init(agent: String, member: TeamMember?, current: String?, onPick: @escaping (String?) -> Void) {
        self.agent = agent; self.member = member; self.current = current; self.onPick = onPick
    }

    private var begun: Bool { member?.begun == true }
    private var follow: String { begun ? "跟随对话" : "默认模型" }

    var body: some View {
        TeamPage(spacing: 8, top: 4) {
            HStack(spacing: 8) {
                Text(model.agentName(agent)).pocketText(PType.label).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if begun { Text("下一轮生效").pocketText(PType.caption).foregroundStyle(PColor.inkMuted) }
            }.padding(.horizontal, 12).padding(.vertical, 8)
            VStack(spacing: 0) {
                Button { onPick(nil) } label: {
                    PRow(title: follow, subtitle: begun ? "沿用这条对话的模型，不再指定" : nil, icon: current == nil ? "checkmark.circle" : "circle", chevron: false)
                }.accessibilityIdentifier("team-model-auto")
                    .accessibilityAddTraits(current == nil ? [.isSelected] : [])
                if failure != nil || choices?.isEmpty == true {
                    Button { attempt += 1 } label: {
                        PRow(title: "重新读取", subtitle: failure ?? "电脑没有提供模型列表", icon: "Refresh", chevron: false)
                    }.accessibilityIdentifier("team-model-retry")
                } else if let rows = choices {
                    if let current, !rows.contains(where: { $0.id == current }) {
                        PRow(title: current, subtitle: "当前模型未在电脑传入目录中确认", icon: "checkmark.circle", chevron: false)
                            .foregroundStyle(PColor.inkMuted)
                    }
                    ForEach(rows) { row in modelRow(row) }
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取电脑上的模型").pocketText(PType.bodySmall).foregroundStyle(PColor.inkMuted)
                    }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(6).frame(maxWidth: .infinity, alignment: .leading).pocketPanel()
        }
        .accessibilityIdentifier("team-model-menu")
        .task(id: attempt) { await load() }
    }

    private func modelRow(_ row: NativeModel) -> some View {
        let value = row.id
        let label = row.name
        let detail = [value != label ? value : nil, row.raw["isDefault"].bool ? "默认" : nil].compactMap { $0 }.joined(separator: " · ")
        return Button { onPick(value) } label: {
            PRow(title: label, subtitle: detail.isEmpty ? nil : detail, icon: value == current ? "checkmark.circle" : "circle", chevron: false)
        }.accessibilityAddTraits(value == current ? [.isSelected] : [])
            .accessibilityIdentifier("team-model:\(value)")
    }

    private func load() async {
        choices = nil
        failure = nil
        do {
            let loaded = try await model.teamModels(agent: agent, member: member?.name)
            if !Task.isCancelled { choices = loaded }
        } catch is CancellationError {
        } catch {
            if Task.isCancelled { return }
            if let error = error as? PocketError, case .unavailable(let said) = error { failure = said }
            else { failure = "模型目录读取失败" }
        }
    }
}

/// One member being added or changed: what it is called, which agent plays it, and what its part is.
private struct TeamRoleEditor: View {
    @EnvironmentObject private var model: PocketModel
    let initial: TeamRole?
    let taken: [String]
    let agents: [CollabAgent]
    let onCancel: () -> Void
    let onRemove: (() -> Void)?
    var doneLabel: String? = nil
    var task: String? = nil
    var onTask: ((String) -> Void)? = nil
    let onDone: (TeamRole) -> Void
    @State private var name: String
    @State private var agent: String
    @State private var modelName: String?
    @State private var brief: String

    init(initial: TeamRole?, taken: [String], agents: [CollabAgent], onCancel: @escaping () -> Void, onRemove: (() -> Void)? = nil,
         doneLabel: String? = nil, task: String? = nil, onTask: ((String) -> Void)? = nil, onDone: @escaping (TeamRole) -> Void) {
        self.initial = initial; self.taken = taken; self.agents = agents; self.onCancel = onCancel; self.onRemove = onRemove
        self.doneLabel = doneLabel; self.task = task; self.onTask = onTask; self.onDone = onDone
        let start = initial?.agent ?? agents.first?.id ?? CodingAgents.codex
        _name = State(initialValue: initial?.name ?? "")
        _agent = State(initialValue: start)
        _modelName = State(initialValue: initial?.agent == start ? initial?.model : nil)
        _brief = State(initialValue: initial?.brief ?? "")
    }

    private var said: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var problem: String? {
        if said.isEmpty { return nil }
        if !TeamRole.validName(said) { return "名字里不能有空格、@ 和标点" }
        if taken.contains(where: { $0.caseInsensitiveCompare(said) == .orderedSame }) { return "已经有叫这个名字的成员" }
        return nil
    }
    /// The member as the computer has it, while the agent chosen is still the one that plays it.
    private var seated: TeamMember? {
        guard let initial, let member = model.teamFor()?.member(initial.name), member.agent == agent else { return nil }
        return member
    }

    var body: some View {
        TeamPage(spacing: 12, top: 0) {
            HStack(spacing: 12) {
                // The member as it will stand in the team: the drop takes the look of the agent chosen below.
                TeamDrop(agent: agent, status: "idle", size: 48)
                VStack(alignment: .leading, spacing: 6) {
                    Text("名字").pocketText(PType.labelSmall).foregroundStyle(PColor.inkMuted).padding(.leading, 4)
                    TextField("在对话里 @ 它用的名字", text: $name)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .pocketTextField()
                        .onChange(of: name) { _, value in if value.count > TeamRole.nameLimit { name = String(value.prefix(TeamRole.nameLimit)) } }
                        .accessibilityIdentifier("team-role-name")
                }
            }
            if let problem {
                Text(problem).pocketText(PType.caption).foregroundStyle(PColor.danger).padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("team-role-problem")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(teamPresets, id: \.name) { preset in
                        TeamPill(title: preset.name, on: said == preset.name) {
                            // A part's own words go with its name, unless the reader has written the part themselves.
                            if brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || teamPresets.contains(where: { $0.brief == brief }) { brief = preset.brief }
                            name = preset.name
                        }.accessibilityIdentifier("team-preset:\(preset.name)")
                    }
                }
            }
            TeamHeading("由谁来做")
            VStack(spacing: 2) {
                ForEach(agents, id: \.id) { item in
                    let info = model.agents.first { $0.id == item.id }
                    agentRow(id: item.id, name: item.name, note: creationAgentNote(info), selected: agent == item.id,
                             caution: agentCaution(info), running: info?.online == true && info?.reason == nil)
                }
            }
            TeamModelRow(agent: agent, member: seated, current: modelName, tag: "team-role-model") { picked in modelName = picked }
            VStack(alignment: .leading, spacing: 6) {
                Text("分工").pocketText(PType.labelSmall).foregroundStyle(PColor.inkMuted).padding(.leading, 4)
                TextField("它负责什么、不碰什么。每次叫它时都会告诉它", text: $brief, axis: .vertical)
                    .lineLimit(3...8)
                    .pocketTextField()
                    .onChange(of: brief) { _, value in if value.count > TeamRole.briefLimit { brief = String(value.prefix(TeamRole.briefLimit)) } }
                    .accessibilityIdentifier("team-role-brief")
            }
            // What one the lead proposed is asked first once it has joined.
            if let onTask {
                VStack(alignment: .leading, spacing: 6) {
                    Text("加入后先做").pocketText(PType.labelSmall).foregroundStyle(PColor.inkMuted).padding(.leading, 4)
                    TextField("留空就只加入，不派活", text: Binding(get: { task ?? "" }, set: { onTask(String($0.prefix(4000))) }), axis: .vertical)
                        .lineLimit(2...6)
                        .pocketTextField()
                        .accessibilityIdentifier("team-role-task")
                }
            }
            HStack(spacing: 10) {
                Button("取消") { onCancel() }.buttonStyle(PocketButtonStyle(kind: .secondary)).frame(maxWidth: .infinity)
                    .accessibilityIdentifier("team-role-cancel")
                Button(doneLabel ?? (initial == nil ? "加入小组" : "好")) {
                    onDone(TeamRole(name: said, agent: agent, model: modelName, brief: brief.trimmingCharacters(in: .whitespacesAndNewlines)))
                }.buttonStyle(PocketButtonStyle(kind: .primary)).frame(maxWidth: .infinity)
                    .disabled(said.isEmpty || problem != nil || !(model.teamFor() == nil || model.canTeam()))
                    .accessibilityIdentifier("team-role-done")
            }
            if let onRemove {
                Button { onRemove() } label: {
                    HStack(spacing: 5) {
                        PocketGlyph(icon: "DeleteOutline", size: 15)
                        Text("移出小组").pocketText(PType.labelSmall)
                    }.foregroundStyle(PColor.danger).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(PocketRowButtonStyle())
                    .accessibilityIdentifier("team-role-remove")
            }
        }
        .accessibilityIdentifier("team-role-editor")
    }

    private func agentRow(id: String, name: String, note: String?, selected: Bool, caution: Bool, running: Bool) -> some View {
        let own = AgentLooks.accent(id)
        let fill: Color = selected ? (own?.opacity(0.1) ?? PColor.accentSoft.opacity(0.42)) : Color.clear
        return Button {
            agent = id
            modelName = initial?.agent == id ? initial?.model : nil
        } label: {
            HStack(spacing: 12) {
                AgentWell(agent: id, selected: selected, size: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).pocketText(PType.body).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    if let note, !note.isEmpty {
                        HStack(spacing: 5) {
                            if running { Circle().fill(PColor.positive).frame(width: 6, height: 6) }
                            Text(note).pocketText(PType.caption).foregroundStyle(caution ? PColor.warning : PColor.inkMuted).lineLimit(1)
                        }
                    }
                }
                PocketGlyph(icon: "Check", size: 18).foregroundStyle(own ?? PColor.accent).opacity(selected ? 1 : 0).scaleEffect(selected ? 1 : 0.5)
            }.padding(.horizontal, 10).padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                .background(fill, in: RoundedRectangle(cornerRadius: 16))
                .contentShape(RoundedRectangle(cornerRadius: 16))
        }.buttonStyle(PocketRowButtonStyle())
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityIdentifier("team-role-agent:\(id)")
    }
}

extension String {
    /// A conversation's title as the reader knows it: a member's own conversation is named by the instruction it was first given,
    /// which is Pocket's words in a context the reader did not write, and shows none.
    var shownTitle: String { drop(while: { $0.isWhitespace }).hasPrefix(PocketContext.open) ? "" : self }
}
