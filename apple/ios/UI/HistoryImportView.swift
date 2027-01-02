import SwiftUI
import PocketCore

/// HistoryImport.kt on the phone: the sessions an agent keeps of its own, begun in its command line or anywhere else,
/// to bring into Pocket. They are narrowed by project, by how recent and by words; as many as are chosen are brought in
/// one after another, and each goes on here in the same session it was in.
struct HistoryImportView: View {
    @EnvironmentObject private var model: PocketModel
    @Environment(\.dismiss) private var dismiss
    let initialAgent: String
    @State private var agent: String
    @State private var sessions: [AgentSession] = []
    @State private var next: String?
    @State private var store = ""
    @State private var loading = true
    @State private var error: String?
    @State private var chosen: [String] = []
    @State private var project: String?
    @State private var span: HistorySpan = .all
    @State private var query = ""
    @State private var showHere = false
    /// While sessions are being brought in: how many are done of how many.
    @State private var progress: ImportProgress?
    @State private var outcome: HistoryOutcome?
    @State private var readTicket = UUID()
    @State private var now: Int64 = Int64(Date().timeIntervalSince1970)
    private var motion = PocketMotionPolicy()

    struct ImportProgress: Equatable { var done: Int; var total: Int }
    private struct ReadRequest: Equatable { let agent: String; let online: Bool }

    init(initialAgent: String) {
        self.initialAgent = initialAgent
        _agent = State(initialValue: initialAgent)
    }

    private var importing: Bool { progress != nil }
    /// The agents it may be asked of: those the computer can run. Whether one keeps sessions to list is its own to say.
    private var agents: [String] {
        let offered = model.agents.filter { $0.installed && $0.reason != "adapter_missing" }.map(\.id)
        return offered.contains(initialAgent) ? offered : [initialAgent] + offered
    }
    private var agentName: String { model.agentName(agent) }
    private var projects: [String] { AgentHistory.projects(sessions) }
    private var shown: [AgentSession] { AgentHistory.shown(sessions, cwd: project, span: span, query: query, here: showHere, now: now) }
    private var picked: Set<String> { Set(chosen) }
    private var choosable: [AgentSession] { shown.filter { !$0.here } }
    private var allShownChosen: Bool { !choosable.isEmpty && choosable.allSatisfy { picked.contains($0.sessionId) } }
    private var toImport: [AgentSession] { sessions.filter { picked.contains($0.sessionId) && !$0.here } }
    private var submitLabel: String {
        if let progress { return "正在导入 \(progress.done + 1)/\(progress.total)…" }
        return toImport.isEmpty ? "选择要导入的会话" : "导入 \(toImport.count) 个会话"
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                controls
                listRows
            }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 12).frame(maxWidth: .infinity, alignment: .leading)
        }.scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
            .pocketNavigation(title: "导入 \(agentName) 历史会话")
            .accessibilityIdentifier("history-import")
            .task(id: ReadRequest(agent: agent, online: model.online)) {
                now = Int64(Date().timeIntervalSince1970)
                if model.online { await read(more: false) } else { loading = false }
            }
            .onChange(of: sessions) { _, _ in now = Int64(Date().timeIntervalSince1970) }
    }

    // MARK: Filters

    @ViewBuilder private var controls: some View {
        if agents.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(agents, id: \.self) { id in
                        pill(model.agentName(id), selected: agent == id, enabled: !importing, identifier: "history-agent:\(id)") { selectAgent(id) }
                    }
                }.padding(.vertical, 2)
            }.accessibilityIdentifier("history-agents")
        }
        HStack(spacing: 10) {
            PocketGlyph(icon: "Search", size: 18).foregroundStyle(PColor.muted)
            TextField("搜索标题或目录", text: $query).pocketTextField(bare: true)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            if !query.isEmpty {
                Button { query = "" } label: { PocketGlyph(icon: "Close", size: 16).frame(width: 40, height: 40) }
                    .accessibilityLabel("清空搜索")
            }
        }.padding(.leading, 14).padding(.trailing, 4).frame(minHeight: 48)
            .background(PColor.sunken.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(PColor.line.opacity(0.25), lineWidth: 0.7))
            .accessibilityIdentifier("history-search")
        // How recent, then which project: the projects are those the sessions read so far were in.
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(HistorySpan.allCases, id: \.self) { value in
                    pill(value.label, selected: span == value, identifier: "history-span:\(value.name)") { span = value }
                }
            }.padding(.vertical, 2)
        }.accessibilityIdentifier("history-spans")
        if projects.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    pill("全部项目", selected: project == nil, identifier: "history-project-all") { project = nil }
                    ForEach(projects, id: \.self) { cwd in
                        pill(SessionsPresentation.pathName(cwd),
                             selected: project != nil && AgentHistory.place(project ?? "") == AgentHistory.place(cwd),
                             identifier: "history-project:\(AgentHistory.place(cwd))") { project = cwd }
                            .frame(maxWidth: 200)
                    }
                }.padding(.vertical, 2)
            }.accessibilityIdentifier("history-projects")
        }
        HStack(spacing: 6) {
            Button { toggleAll() } label: {
                HStack(spacing: 8) {
                    PocketGlyph(icon: allShownChosen ? "CheckCircle" : "RadioButtonUnchecked", size: 22)
                        .foregroundStyle(allShownChosen ? PColor.accent : PColor.muted)
                    Text("全选").font(PFont.label).foregroundStyle(PColor.ink)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(PocketRowButtonStyle()).disabled(importing || choosable.isEmpty)
                .accessibilityAddTraits(allShownChosen ? [.isSelected] : [])
                .accessibilityIdentifier("history-select-all")
            Spacer(minLength: 4)
            if !picked.isEmpty {
                Text("已选 \(toImport.count) 个").font(PFont.labelSmall).foregroundStyle(PColor.inkMuted).padding(.trailing, 8)
            }
            Toggle(isOn: $showHere) {
                Text("显示已在 Pocket 的").font(PFont.labelSmall).foregroundStyle(PColor.inkMuted)
            }.toggleStyle(.switch).tint(PColor.accent).fixedSize()
                .accessibilityIdentifier("history-show-here")
        }.padding(.vertical, 2)
    }

    private func pill(_ title: String, selected: Bool, enabled: Bool = true, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(selected ? PFont.label.weight(.semibold) : PFont.label)
                .foregroundStyle(selected ? PColor.ink : PColor.muted).lineLimit(1)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background { if selected { Capsule().fill(PColor.fillStrong) } else { Capsule().strokeBorder(PColor.line.opacity(0.4), lineWidth: 1) } }
                .frame(minHeight: 44)
        }.buttonStyle(PocketRowButtonStyle()).disabled(!enabled)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityIdentifier(identifier)
    }

    // MARK: The sessions

    @ViewBuilder private var listRows: some View {
        if !model.online {
            note("暂时无法连接电脑。已缓存的对话和草稿仍保留在本机。")
        } else if let error {
            VStack(alignment: .leading, spacing: 8) {
                Text(error).pocketText(PType.bodySmall).foregroundStyle(PColor.danger).accessibilityIdentifier("history-error")
                Button("重试") { Task { await read(more: false) } }.buttonStyle(PocketButtonStyle(kind: .secondary)).disabled(loading)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
        } else if loading && sessions.isEmpty {
            HStack(spacing: 10) {
                QuietWorking()
                Text("正在读取 \(agentName) 的会话…").pocketText(PType.bodySmall).foregroundStyle(PColor.inkMuted)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("history-loading")
        } else if sessions.isEmpty {
            note("\(agentName) 还没有会话")
        } else if shown.isEmpty {
            note("没有符合条件的会话")
        }
        ForEach(shown) { session in
            HistoryImportRow(session: session, chosen: picked.contains(session.sessionId), enabled: !importing,
                             source: PocketModel.historySource(session, mixed: showHere), now: now,
                             onToggle: { toggle(session.sessionId) }, onOpen: openAction(session))
        }
        if next != nil && error == nil && model.online {
            Button { Task { await read(more: true) } } label: {
                Text(loading ? "正在读取…" : "加载更早的会话").frame(maxWidth: .infinity)
            }.buttonStyle(PocketButtonStyle(kind: .secondary)).disabled(loading || importing)
                .padding(.vertical, 12).accessibilityIdentifier("history-more")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).pocketText(PType.body).foregroundStyle(PColor.inkMuted)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("history-note")
    }

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let outcome {
                if outcome.brought > 0 {
                    Text("已导入 \(outcome.brought) 个会话，可在对话列表里找到").pocketText(PType.bodySmall).foregroundStyle(PColor.positive)
                        .padding(.horizontal, 12).accessibilityIdentifier("history-brought")
                }
                if let why = outcome.failed.first {
                    Text("\(outcome.failed.count) 个没有导入：\(why)").pocketText(PType.bodySmall).foregroundStyle(PColor.danger)
                        .padding(.horizontal, 12).accessibilityIdentifier("history-failed")
                }
            }
            Text("导入后在 Pocket 和命令行都能接着聊，但别同时在两边聊").pocketText(PType.bodySmall).foregroundStyle(PColor.inkMuted).padding(.horizontal, 12)
            Button { start() } label: {
                HStack(spacing: 12) {
                    Text(submitLabel).frame(maxWidth: .infinity, alignment: .leading)
                    if importing { QuietWorking() }
                }.frame(minHeight: 30)
            }.buttonStyle(PocketButtonStyle(kind: .primary))
                .disabled(importing || !model.online || toImport.isEmpty)
                .accessibilityIdentifier("history-submit")
        }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 16).frame(maxWidth: .infinity, alignment: .leading)
            .background(PColor.bg)
    }

    // MARK: Doing

    private func selectAgent(_ id: String) {
        guard id != agent, !importing else { return }
        agent = id; sessions = []; next = nil; store = ""; chosen = []; project = nil; outcome = nil; error = nil; loading = true
    }

    private func toggle(_ id: String) {
        if let index = chosen.firstIndex(of: id) { chosen.remove(at: index) } else { chosen.append(id) }
    }

    private func toggleAll() {
        let ids = choosable.map(\.sessionId)
        if allShownChosen {
            let drop = Set(ids)
            chosen.removeAll { drop.contains($0) }
        } else {
            var seen = Set(chosen)
            for id in ids where seen.insert(id).inserted { chosen.append(id) }
        }
    }

    private func openAction(_ session: AgentSession) -> (() -> Void)? {
        guard let thread = session.threadId, !store.isEmpty, let computer = model.computer?.id, !computer.isEmpty else { return nil }
        return {
            dismiss()
            Task { await model.openAgentSession(agent: agent, store: store, thread: thread) }
        }
    }

    @MainActor private func read(more: Bool) async {
        let ticket = UUID(); readTicket = ticket
        loading = true; error = nil
        defer { if readTicket == ticket { loading = false } }
        do {
            let page = try await model.historyList(agent: agent, cursor: more ? next : nil)
            guard readTicket == ticket else { return }
            if more {
                var seen = Set(sessions.map(\.sessionId))
                sessions += page.sessions.filter { seen.insert($0.sessionId).inserted }
            } else { sessions = page.sessions }
            next = page.next; store = page.store
        } catch is CancellationError { }
        catch PocketError.staleConnection { }
        catch { if readTicket == ticket { self.error = PocketModel.historyFailure(error, agent: agentName) } }
    }

    /// Brings the chosen sessions in one after another, saying how many came and why each of the others did not.
    @MainActor private func start() {
        guard !toImport.isEmpty, !importing else { return }
        let batch = toImport, name = agentName, agent = agent
        outcome = nil
        Task { @MainActor in
            var brought = 0
            var failed: [String] = []
            for (index, session) in batch.enumerated() {
                progress = ImportProgress(done: index, total: batch.count)
                do {
                    _ = try await model.historyImportSession(agent: agent, session: session)
                    brought += 1
                } catch is CancellationError { break }
                catch PocketError.staleConnection { break }
                catch { failed.append(PocketModel.historyFailure(error, agent: name)) }
            }
            progress = nil
            outcome = HistoryOutcome(brought: brought, failed: failed)
            chosen = []
            // The conversations are read again once the sessions asked for are brought in.
            if model.online { try? await model.loadChats() }
            await read(more: false)
        }
    }
}

/// One session: whether it is chosen, what it is called, the project it was in and when it last changed, and where it
/// stands here. One that is here already is not chosen but opened.
private struct HistoryImportRow: View {
    let session: AgentSession
    let chosen: Bool
    let enabled: Bool
    let source: String?
    let now: Int64
    let onToggle: () -> Void
    let onOpen: (() -> Void)?

    init(session: AgentSession, chosen: Bool, enabled: Bool, source: String?, now: Int64, onToggle: @escaping () -> Void, onOpen: (() -> Void)?) {
        self.session = session; self.chosen = chosen; self.enabled = enabled; self.source = source; self.now = now
        self.onToggle = onToggle; self.onOpen = onOpen
    }

    var body: some View {
        let time = SessionsPresentation.relativeTime(Double(session.updatedAt) * 1000, now: Date(timeIntervalSince1970: TimeInterval(now))) ?? ""
        let place = [SessionsPresentation.pathName(session.cwd), time].filter { !$0.isEmpty }.joined(separator: " · ")
        let blank = session.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        Group {
            if session.here {
                Button { onOpen?() } label: { content(time: place, blank: blank) }
                    .buttonStyle(PocketRowButtonStyle()).disabled(!enabled || onOpen == nil)
            } else {
                Button { onToggle() } label: { content(time: place, blank: blank) }
                    .buttonStyle(PocketRowButtonStyle()).disabled(!enabled)
                    .accessibilityAddTraits(chosen ? [.isSelected] : [])
            }
        }.accessibilityIdentifier("history-session:\(session.sessionId)")
    }

    private func content(time: String, blank: Bool) -> some View {
        HStack(spacing: 6) {
            if session.here {
                PocketGlyph(icon: "CheckCircle", size: 20).foregroundStyle(PColor.positive).frame(width: 48, height: 48)
            } else {
                PocketGlyph(icon: chosen ? "CheckCircle" : "RadioButtonUnchecked", size: 22)
                    .foregroundStyle(chosen ? PColor.accent : PColor.muted).frame(width: 44, height: 48)
            }
            VStack(alignment: .leading, spacing: 1) {
                if blank {
                    Text("未命名会话").pocketText(PType.body).foregroundStyle(PColor.inkMuted).lineLimit(1)
                } else {
                    Text(session.title).pocketText(PType.body).lineLimit(1)
                }
                Text(time).pocketText(PType.caption).foregroundStyle(PColor.inkMuted).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let source {
                TeamBadge(source, tone: session.here ? .positive : .neutral).frame(maxWidth: 140)
            }
        }.padding(.trailing, 6).padding(.vertical, 4).frame(minHeight: 60).contentShape(Rectangle())
    }
}
