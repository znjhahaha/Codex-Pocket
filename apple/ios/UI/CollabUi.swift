import SwiftUI
import PocketCore

/// CollabUi.kt: the conversations this one works with, the sheet that hands it on or gives a task out, and where a
/// conversation that another one led to comes from.

/// How a link reads from the conversation `chat` it is shown in: where the work went, or where it came from.
func collabLabel(_ link: CollabLink, _ chat: Chat?) -> String {
    let outward = link.from.isOf(chat)
    if link.handoff { return outward ? "交给 \(link.to.name)" : "接自 \(link.from.name)" }
    return outward ? "派给 \(link.to.name)" : "\(link.from.name) 派来的任务"
}

/// How the far end stands, in a word.
func collabStatus(_ link: CollabLink) -> String {
    switch link.status {
    case "starting": return "正在开始"
    case "running": return "进行中"
    case "waiting": return "等你确认"
    case "completed": return "已完成"
    case "interrupted": return "已停止"
    default: return "没有完成"
    }
}

/// Why the far end could not be begun, where the computer said.
func collabFailure(_ link: CollabLink) -> String? {
    guard let error = link.error else { return nil }
    switch error {
    case "agent_not_installed": return "电脑上未安装 \(link.to.name)"
    case "agent_auth_required": return "\(link.to.name) 还没有登录，请先在电脑上登录"
    case "agent_start_failed", "agent_adapter_missing": return "\(link.to.name) 没有启动起来"
    case "runtime_offline", "runtime_unavailable": return "\(link.to.name) 在电脑上没有运行"
    case "rejected": return link.handoff ? "这条对话里还没有可以交接的内容" : "电脑没有接受这次请求"
    default: return "没能开始"
    }
}

/// The end of `link` that is not `chat`: the conversation a tap on the link leads to.
func collabOther(_ link: CollabLink, _ chat: Chat?) -> CollabEnd { link.from.isOf(chat) ? link.to : link.from }

/// An agent a conversation can be handed to or given to: its id and the name people call it.
struct CollabAgent: Identifiable, Hashable {
    let id: String
    let name: String
}

/// The conversations this one works with, above the composer: one capsule each, led by the other agent's mark, which is
/// at work while the far end is. A tap opens what there is to say of the link.
struct CollabStrip: View {
    let links: [CollabLink]
    let chat: Chat
    let onOpen: (CollabLink) -> Void
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(links) { link in CollabChip(link: link, chat: chat) { onOpen(link) } }
            }.padding(.horizontal, 16)
        }.accessibilityIdentifier("collab-strip")
    }
}

private struct CollabChip: View {
    let link: CollabLink
    let chat: Chat
    let onTap: () -> Void
    var body: some View {
        let other = collabOther(link, chat)
        let waiting = link.status == "waiting"
        let failed = link.status == "failed"
        let fill: Color = waiting ? PColor.warningSoft : failed ? PColor.dangerSoft : PColor.fillStrong.opacity(0.75)
        let ink: Color = waiting ? PColor.warning : failed ? PColor.onDangerSoft : PColor.ink
        let label = collabLabel(link, chat)
        let status = collabStatus(link)
        Button(action: onTap) {
            HStack(spacing: 6) {
                // A failed start has nobody at the far end: the mark goes quiet with the words.
                AgentMark(agent: other.agent, size: 16, tint: failed ? ink : nil, working: link.underWay && !waiting)
                Text(label).pocketText(PType.label).foregroundStyle(ink).lineLimit(1).frame(maxWidth: 168, alignment: .leading)
                CollabStatusMark(status: link.status, ink: ink)
            }.padding(.leading, 9).padding(.trailing, 12).frame(height: 34)
                .background(fill, in: Capsule())
                .frame(minHeight: 44)
        }.buttonStyle(PocketRowButtonStyle())
            .accessibilityElement(children: .combine)
            .accessibilityLabel(label).accessibilityValue(status)
            .accessibilityIdentifier("collab-chip:" + link.id)
    }
}

/// How the far end stands, drawn: nothing while it works (its mark is moving), a dot while it waits, a tick when it is done.
private struct CollabStatusMark: View {
    let status: String
    let ink: Color
    @ViewBuilder var body: some View {
        switch status {
        case "waiting": Circle().fill(PColor.warning).frame(width: 7, height: 7)
        case "completed": PocketGlyph(icon: "Check", size: 14).foregroundStyle(PColor.positive)
        case "failed": PocketGlyph(icon: "ErrorOutline", size: 14).foregroundStyle(ink)
        case "interrupted": PocketGlyph(icon: "StopCircle", size: 14).foregroundStyle(PColor.inkMuted)
        default: EmptyView()
        }
    }
}

/// Two agents and the way between them: who gave, who took, and whether the taker is at work.
private struct CollabPair: View {
    let link: CollabLink
    var body: some View {
        let working = link.underWay && link.status != "waiting"
        HStack(spacing: 0) {
            CollabParty(end: link.from, working: false).frame(maxWidth: .infinity)
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle().fill(link.status == "failed" ? PColor.danger : PColor.inkMuted).frame(width: 5, height: 5)
                        .opacity(working ? 0.7 : 0.35)
                }
                PocketGlyph(icon: "ArrowForward", size: 15).foregroundStyle(PColor.inkMuted)
            }.padding(.horizontal, 4).accessibilityIdentifier("collab-way")
            CollabParty(end: link.to, working: working).frame(maxWidth: .infinity)
        }.accessibilityElement(children: .contain)
    }
}

private struct CollabParty: View {
    let end: CollabEnd
    let working: Bool
    var body: some View {
        VStack(spacing: 6) {
            AgentWell(agent: end.agent, selected: true, size: 46, working: working)
            Text(end.name).pocketText(PType.label).lineLimit(1)
            if !end.title.isEmpty { Text(end.title).pocketText(PType.caption).foregroundStyle(PColor.inkMuted).lineLimit(1) }
        }
    }
}

/// What there is to say of one link: the two agents, how the far end stands, what was asked of it and what it answered.
/// From here the other conversation is opened, and what a task came to is taken back into the message being written.
struct CollabDetailSheet: View {
    @EnvironmentObject private var model: PocketModel
    let link: CollabLink
    let chat: Chat
    let onDismiss: () -> Void
    let onOpen: (CollabEnd) -> Void
    let onTakeBack: (String) -> Void
    init(link: CollabLink, chat: Chat, onDismiss: @escaping () -> Void, onOpen: @escaping (CollabEnd) -> Void,
         onTakeBack: @escaping (String) -> Void) {
        self.link = link; self.chat = chat; self.onDismiss = onDismiss; self.onOpen = onOpen; self.onTakeBack = onTakeBack
    }
    var body: some View {
        let other = collabOther(link, chat)
        let outward = link.from.isOf(chat)
        let failure = collabFailure(link)
        let result = link.result.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || link.underWay ? nil : $0 }
        VStack(alignment: .leading, spacing: 14) {
            CollabPair(link: link).padding(.top, 4)
            HStack(spacing: 6) {
                Text(collabStatus(link)).pocketText(PType.label).foregroundStyle(statusColor)
                    .accessibilityIdentifier("collab-detail-status")
                if link.by == "agent" {
                    Text("\(link.from.name) 自己派的").pocketText(PType.caption).foregroundStyle(PColor.inkMuted)
                        .padding(.horizontal, 6).padding(.vertical, 1).background(PColor.fillStrong, in: Capsule())
                }
            }.frame(maxWidth: .infinity)
            if let failure { Text(failure).pocketText(PType.bodySmall).foregroundStyle(PColor.danger).accessibilityIdentifier("collab-detail-failure") }
            if link.status == "waiting" { Text("\(link.to.name) 在等你确认一步操作，打开那条对话处理。").pocketText(PType.bodySmall).foregroundStyle(PColor.warning) }
            if !link.note.isEmpty { CollabQuote(title: link.handoff ? "交代的话" : "任务", text: link.note, tag: "collab-detail-note") }
            if let result { CollabQuote(title: link.handoff ? "最近的回答" : "结果", text: result, tag: "collab-detail-result") }
            HStack(spacing: 10) {
                // What a task came to goes back to where it was given, as the start of the next message there.
                if let result, outward, !link.handoff {
                    Button { onTakeBack(result); onDismiss() } label: {
                        HStack(spacing: 5) { PocketGlyph(icon: "SubdirectoryArrowRight", size: 16); Text("带回结果") }
                    }.buttonStyle(PocketButtonStyle(kind: .secondary)).frame(maxWidth: .infinity).accessibilityIdentifier("collab-take-back")
                }
                Button { onOpen(other); onDismiss() } label: {
                    HStack(spacing: 5) { Text("打开对话"); PocketGlyph(icon: "ArrowForward", size: 16) }
                }.buttonStyle(PocketButtonStyle(kind: .primary)).frame(maxWidth: .infinity).disabled(!other.begun).accessibilityIdentifier("collab-open")
            }
        }.padding(.horizontal, 20).padding(.bottom, 16).accessibilityIdentifier("collab-detail")
    }
    private var statusColor: Color {
        switch link.status {
        case "waiting": return PColor.warning
        case "failed": return PColor.danger
        case "completed": return PColor.positive
        default: return PColor.inkMuted
        }
    }
}

private struct CollabQuote: View {
    let title: String
    let text: String
    let tag: String
    @State private var open = false
    init(title: String, text: String, tag: String) { self.title = title; self.text = text; self.tag = tag }
    var body: some View {
        let long = text.count > 320 || text.filter { $0 == "\n" }.count > 5
        VStack(alignment: .leading, spacing: 6) {
            Text(title).pocketText(PType.labelSmall).foregroundStyle(PColor.inkMuted)
            VStack(alignment: .leading, spacing: 0) {
                Text(text).pocketText(PType.bodySmall).lineLimit(open || !long ? nil : 6).accessibilityIdentifier(tag)
                if long { Text(open ? "收起" : "展开全文").pocketText(PType.caption).foregroundStyle(PColor.accent).padding(.top, 6) }
            }.padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                .background(PColor.sunken, in: RoundedRectangle(cornerRadius: 12))
                .contentShape(RoundedRectangle(cornerRadius: 12))
                .onTapGesture { if long { open.toggle() } }
        }
    }
}

/// Hands the conversation to another agent, or gives another agent a task from it: which of the two, who, and what to
/// say. The agents are those the computer can run, each by its own mark; the conversation's own agent is offered too,
/// since a fresh conversation of the same agent is a way on as well.
struct CollabSheet: View {
    @EnvironmentObject private var model: PocketModel
    let initialKind: String
    let onStart: (String, String, String) -> Void
    @State private var kind: String
    @State private var chosen: String?
    @State private var note = ""
    init(initialKind: String, onStart: @escaping (String, String, String) -> Void) {
        self.initialKind = initialKind; self.onStart = onStart
        _kind = State(initialValue: initialKind == "delegate" ? "delegate" : "handoff")
    }
    var body: some View {
        let chat = model.selected
        let agents = model.collabAgents()
        let picked = chosen ?? agents.first { $0.id != chat?.agent }?.id ?? agents.first?.id ?? CodingAgents.codex
        let name = agents.first { $0.id == picked }?.name ?? CodingAgents.displayName(picked)
        let handoff = kind == "handoff"
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                segment("接力", value: "handoff", handoff)
                segment("派任务", value: "delegate", !handoff)
            }.accessibilityIdentifier("collab-kind")
            Text(handoff ? "带着这条对话说过的内容，换一个 Agent 接着做。原对话不动。" : "另开一条对话去做一件事，做完可以把结果带回这里。")
                .pocketText(PType.caption).foregroundStyle(PColor.inkMuted).lineLimit(2).padding(.horizontal, 4)
            VStack(spacing: 2) {
                ForEach(agents) { agent in
                    let info = model.agents.first { $0.id == agent.id }
                    Button { chosen = agent.id } label: {
                        HStack(spacing: 10) {
                            AgentWell(agent: agent.id, selected: picked == agent.id, size: 34)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(agent.name).pocketText(PType.body).lineLimit(1)
                                if let note = creationAgentNote(info) {
                                    Text(note).pocketText(PType.caption).foregroundStyle(agentCaution(info) ? PColor.warning : PColor.inkMuted).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                            if info?.online == true && info?.reason == nil {
                                Circle().fill(PColor.positive).frame(width: 6, height: 6)
                            }
                        }.padding(.horizontal, 10).padding(.vertical, 6).frame(minHeight: 48)
                            .background(picked == agent.id ? PColor.fillStrong : Color.clear, in: RoundedRectangle(cornerRadius: 14))
                            .contentShape(RoundedRectangle(cornerRadius: 14))
                    }.buttonStyle(PocketRowButtonStyle()).disabled(model.collabPending)
                        .accessibilityAddTraits(picked == agent.id ? [.isSelected] : [])
                        .accessibilityIdentifier("collab-agent:\(agent.id)")
                }
            }
            TextField(handoff ? "接下来做什么（可不填）" : "要它做什么", text: $note, axis: .vertical)
                .pocketTextField().lineLimit(2...6).disabled(model.collabPending)
                .onChange(of: note) { _, value in if value.count > 4000 { note = String(value.prefix(4000)) } }
                .accessibilityIdentifier("collab-note")
            // Asked, the sheet has done its part: the link arrives on the page under it and says how the far end gets on.
            Button {
                onStart(kind, picked, note)
            } label: {
                HStack(spacing: 5) {
                    PocketGlyph(icon: handoff ? "ArrowForward" : "CallSplit", size: 16)
                    Text(handoff ? "交给 \(name)" : "派给 \(name)")
                }.frame(maxWidth: .infinity)
            }.buttonStyle(PocketButtonStyle(kind: .primary)).frame(maxWidth: .infinity)
                .disabled(model.collabPending || chat == nil || !model.canCollaborate(chat) || (kind == "delegate" && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                .accessibilityIdentifier("collab-start")
        }.padding(.horizontal, 16).padding(.bottom, 16).accessibilityIdentifier("collab-sheet")
    }
    private func segment(_ title: String, value: String, _ on: Bool) -> some View {
        Button { kind = value } label: {
            Text(title).pocketText(PType.label).foregroundStyle(on ? PColor.onSolid : PColor.ink)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(on ? PColor.solid : Color.clear, in: Capsule())
        }.buttonStyle(PocketRowButtonStyle()).disabled(model.collabPending)
            .accessibilityAddTraits(on ? [.isSelected] : [])
    }
}

/// Why an agent cannot be offered as it stands, where it cannot: the computer's own words for what is missing.
func creationAgentNote(_ info: AgentInfo?) -> String? {
    guard let info else { return nil }
    switch info.reason {
    case "adapter_missing": return "电脑端 Pocket 需要更新"
    case "start_failed": return "上次没有启动起来"
    case "auth_required": return "电脑上未登录"
    default: break
    }
    if !info.installed { return "电脑上未安装" }
    return info.online ? "运行中" : nil
}

func agentCaution(_ info: AgentInfo?) -> Bool {
    info?.reason == "auth_required" || info?.reason == "start_failed"
}

/// Where a conversation comes from, above the message that begins it: the agent it was handed over by, or the one that
/// gave it its task. What Pocket carried over for the agent is not the reader's words, and opens only when asked for.
struct PocketContextCard: View {
    let context: PocketContext
    @State private var open = false
    init(context: PocketContext) { self.context = context }
    var body: some View {
        let from = context.from.isEmpty ? CodingAgents.displayName(context.agent) : context.from
        let label = context.handoff ? "接自 \(from)" : "\(from) 派来的任务"
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                AgentMark(agent: context.agent, size: 16)
                VStack(alignment: .leading, spacing: 0) {
                    Text(label).pocketText(PType.label).lineLimit(1)
                    if !context.title.isEmpty { Text(context.title).pocketText(PType.caption).foregroundStyle(PColor.inkMuted).lineLimit(1) }
                }
                if !context.body.isEmpty {
                    PocketGlyph(icon: "ExpandMore", size: 16).rotationEffect(.degrees(open ? 180 : 0)).foregroundStyle(PColor.inkMuted)
                }
            }
            if open && !context.body.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("带过去的内容").pocketText(PType.labelSmall).foregroundStyle(PColor.inkMuted)
                    ScrollView { Text(context.body).pocketText(PType.caption).foregroundStyle(PColor.inkMuted).accessibilityIdentifier("pocket-context-body") }
                        .frame(maxHeight: 220)
                }.padding(.top, 8)
            }
        }.padding(.horizontal, 12).padding(.vertical, 9)
            .background(PColor.sunken, in: RoundedRectangle(cornerRadius: 12))
            .frame(maxWidth: 320, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .onTapGesture { if !context.body.isEmpty { open.toggle() } }
            .accessibilityElement(children: .contain)
            .accessibilityValue(open ? "已展开" : "已收起")
            .accessibilityIdentifier("pocket-context")
    }
}

/// The context Pocket put ahead of a user message and the reader's own words without it; nil where it is led by none.
func userMessageContext(_ text: String) -> (PocketContext, String)? { PocketContext.split(text) }
