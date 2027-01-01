import SwiftUI
import PocketCore

/// TaskCenter.kt: followed messages and the conversations working or waiting for the reader, as cards by lane.
struct TaskCenterView: View {
    @EnvironmentObject private var model: PocketModel
    @State private var filter: String?
    @State private var cached: [String: Timeline] = [:]
    @State private var summaries: [String: String] = [:]
    @State private var busy: Set<String> = []

    /// Approvals that still wait for the reader: not hooks, not already being answered, not acknowledged.
    private var approvals: [PendingApproval] {
        model.approvals.filter { approval in
            guard !approval.deliveryPending, !TaskCenter.isHook(approval.method) else { return false }
            return !model.outbox.contains { $0.scope == "approval:" + approval.id && $0.state.unresolved }
        }
    }
    private func status(_ chat: Chat) -> String {
        let online = model.online && model.runtimes.contains { $0.id == chat.runtimeID && $0.online }
        return TaskCenter.homeStatus(chat: chat,
            approval: approvals.contains { $0.runtimeID == chat.runtimeID && $0.threadID == chat.key.thread },
            blockingCommand: model.outbox.contains { $0.state.unresolved && $0.scope == chat.id },
            online: online, selected: model.selected?.key == chat.key, activeTurn: model.timeline.activeTurn != nil)
    }
    private var rows: [TaskCenter.Row] {
        TaskCenter.rows(follows: Array(model.follows.values), chats: model.chats, computerID: model.computer?.id ?? "",
                        selected: model.selected?.key, timeline: model.timeline, cached: { cached[$0.encoded] },
                        approvals: approvals, status: { status($0) })
    }

    var body: some View {
        let rows = self.rows
        let projects = ordered(rows.map(\.cwd))
        VStack(spacing: 0) {
            if projects.count > 1 || filter != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        projectPill(nil, title: "全部项目")
                        ForEach(projects, id: \.self) { path in
                            projectPill(path, title: SessionsPresentation.pathName(path).isEmpty ? "无项目" : SessionsPresentation.pathName(path))
                        }
                    }.padding(.horizontal, 16)
                }.padding(.vertical, 6)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if rows.isEmpty { Text("暂无需要跟进的任务").pocketText(PType.body).foregroundStyle(PColor.inkMuted) }
                    ForEach(TaskCenter.Lane.allCases, id: \.self) { lane in
                        let group = rows.filter { $0.lane == lane && (filter == nil || $0.cwd == filter) }
                        if !group.isEmpty {
                            Text(lane.title).pocketText(PType.labelSmall).foregroundStyle(PColor.inkMuted).accessibilityAddTraits(.isHeader)
                            ForEach(group) { row in card(row) }
                        }
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .pocketNavigation(title: "任务中心")
        .task(id: CacheRequest(ids: model.chats.map(\.id), selected: model.selected?.id, computer: model.computer?.id)) { await loadCached() }
    }
    private func ordered(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }
    private func projectPill(_ path: String?, title: String) -> some View {
        Button { filter = path } label: {
            Text(title).font(filter == path ? PFont.label.weight(.semibold) : PFont.label)
                .foregroundStyle(filter == path ? PColor.ink : PColor.muted).lineLimit(1)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background { if filter == path { Capsule().fill(PColor.fillStrong) } }
                .frame(minWidth: 56, minHeight: 44)
        }.buttonStyle(.plain).accessibilityAddTraits(filter == path ? [.isSelected] : [])
    }
    /// Timelines of conversations that are not open come from the phone's cache, the way Android reads its Room cache.
    private func loadCached() async {
        guard let store = model.store, let computer = model.computer?.id else { return }
        var next: [String: Timeline] = [:]
        for chat in model.chats where chat.key.computer == computer && model.selected?.key != chat.key {
            let state = status(chat)
            guard state == "pending" || state == "inProgress" else { continue }
            if let timeline = try? await store.get(Timeline.self, bucket: "timeline", key: chat.id) { next[chat.id] = timeline }
        }
        cached = next
    }
    @ViewBuilder private func card(_ row: TaskCenter.Row) -> some View {
        let task = row.follow
        let state = row.chat.map(status) ?? "offline"
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                Text(SessionsPresentation.pathName(row.cwd).isEmpty ? "无项目" : SessionsPresentation.pathName(row.cwd))
                    .pocketText(PType.labelSmall).foregroundStyle(PColor.inkMuted).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if row.total > 0 { Text("\(row.done) / \(row.total)").pocketText(PType.labelSmall) }
            }
            Text(row.title).pocketText(PType.body).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
            if !row.action.isEmpty { Text(row.action).pocketText(PType.bodySmall).foregroundStyle(PColor.inkMuted).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading) }
            if row.total > 0 {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(PColor.fill)
                        Capsule().fill(PColor.ink).frame(width: geometry.size.width * min(1, max(0, CGFloat(row.done) / CGFloat(max(1, row.total)))))
                    }
                }.frame(height: 4).accessibilityHidden(true)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if let chat = row.chat { action("查看会话") { open(chat, link: nil) } }
                    if let task, task.ended {
                        if !task.accepted, let chat = row.chat, !["inProgress", "pending", "unknown"].contains(state) {
                            action("继续") { open(chat, link: task) }
                        }
                        action(task.accepted ? "重新打开" : "确认完成") {
                            model.run("task-accept") { try await model.acceptFollow(task, done: !task.accepted) }
                        }
                    }
                    // The summary is written by a Codex of the computer's own: it is not offered for another agent's conversation.
                    if let task, let chat = row.chat, chat.isCodex, model.capabilities.contains("tasks.summary.v1") {
                        action("AI 摘要", enabled: !busy.contains(task.id) && model.online) { summarize(task) }
                    }
                }
            }
            if let task, busy.contains(task.id) || !(summaries[task.id] ?? "").isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    if busy.contains(task.id) { QuietWorking().frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4) }
                    else {
                        Text("AI 摘要").pocketText(PType.labelSmall)
                        Text(summaries[task.id] ?? "").pocketText(PType.bodySmall).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.accessibilityElement(children: .combine).accessibilityIdentifier("task-summary")
            }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).pocketPanel()
            .accessibilityIdentifier("task-card-" + row.id)
    }
    private func action(_ title: String, enabled: Bool = true, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).font(PFont.label).foregroundStyle(enabled ? PColor.ink : PColor.inkMuted)
                .padding(.horizontal, 14).frame(minHeight: 40)
                .background(PColor.fillStrong.opacity(enabled ? 1 : 0.6), in: Capsule())
        }.buttonStyle(PocketRowButtonStyle()).disabled(!enabled)
    }
    /// Opens the conversation; the composer then continues the followed task when `link` names one.
    private func open(_ chat: Chat, link: Follow?) {
        model.taskNext = link
        model.taskCenterOpen = false
        model.tab = 0
        model.run("open-task") { try await model.open(chat) }
    }
    private func summarize(_ task: Follow) {
        busy.insert(task.id)
        Task { @MainActor in
            defer { busy.remove(task.id) }
            do { summaries[task.id] = try await model.summarize(task) }
            catch { summaries[task.id] = "摘要暂时不可用" }
        }
    }
    private struct CacheRequest: Equatable { let ids: [String]; let selected: String?; let computer: String? }
}
