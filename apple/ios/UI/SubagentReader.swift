import SwiftUI
import PocketCore

/// This reader owns its history. Opening a child never changes the parent's
/// selection, composer, approvals, outbox, or scroll position.
struct SubagentReader: View {
    @EnvironmentObject private var model: PocketModel
    let chat: Chat
    @State private var timeline = Timeline()
    @State private var liveTurns: Set<String> = []
    @State private var source = HistorySource.persisted
    @State private var next: JSON = .null
    @State private var reading = false
    @State private var loaded = false
    @State private var failure: String?
    @State private var failureSince: Date?
    @State private var follow = true
    @State private var expandedProcesses = Set<String>()
    @State private var changeDetail: TimelineItem?
    private var motion = PocketMotionPolicy()
    init(chat: Chat) { self.chat = chat }
    var body: some View {
        let rows = ConversationPresentation.rows(timeline, expanded: expandedProcesses)
        let cards = changeSummaryRows(timeline: timeline, rows: rows.map { RecapRow(id: $0.id, keys: $0.items.map(\.id), folded: $0.processID != nil) })
            .mapValues { summaries in
                summaries.filter { $0.turnId != timeline.activeTurn && timeline.turns[$0.turnId]?.status != "inProgress" }
            }
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if !next.isNull {
                        Button("更早的消息") { Task { await load(older: true) } }.buttonStyle(PocketButtonStyle()).disabled(reading)
                    }
                    if let failure { Text(failure).foregroundStyle(PColor.muted).font(PFont.bodySmall) }
                    if timeline.items.isEmpty {
                        if loaded { PocketEmpty(icon: "person.2", title: "子任务还没有消息", detail: "这里会显示它的工作进展。") }
                        else { QuietWorking().frame(maxWidth: .infinity, minHeight: 120) }
                    }
                    ForEach(rows) { row in
                        VStack(alignment: .leading, spacing: 0) {
                            Group {
                                if let process = row.processID {
                                    ConversationProcessHeader(row: row, expanded: expandedProcesses.contains(process)) {
                                        withAnimation(motion.animation(PocketMotion.state)) {
                                            if expandedProcesses.contains(process) { expandedProcesses.remove(process) }
                                            else { expandedProcesses.insert(process) }
                                        }
                                    }
                                } else if row.activity && row.items.count > 1 { ConversationActivityGroup(items: row.items, chat: chat) }
                                else { TimelineRow(item: row.items[0], chat: chat, editable: false) }
                            }
                            ForEach(cards[row.id] ?? []) { summary in
                                TurnChangesCard(summary: summary) { item in changeDetail = item }
                            }
                        }.padding(.top, row.top).id(row.id)
                    }
                    if timeline.activeTurn != nil { ConversationLiveStatus(timeline: timeline, online: model.online).id(timeline.activeTurn) }
                    Color.clear.frame(height: 1).id("child-bottom").onAppear { follow = true }.onDisappear { follow = false }
                }.padding(.top, 12).padding(.bottom, 20).frame(maxWidth: 720)
                    .padding(.horizontal, 16).frame(maxWidth: .infinity, alignment: .top)
            }.background(PColor.background)
                .onChange(of: timeline.items.last?.text) { _, _ in if follow { proxy.scrollTo("child-bottom", anchor: .bottom) } }
                .onChange(of: timeline.items.count) { previous, _ in if previous == 0 || follow { proxy.scrollTo("child-bottom", anchor: .bottom) } }
        }.pocketNavigation(title: chat.title) {
                NavigationLink { SubagentsView(parent: chat, observed: timeline) } label: {
                    Image(pocket: "person.2").resizable().scaledToFit().frame(width: 21, height: 21).frame(width: 48, height: 48).pocketGlass(in: Circle())
                }.accessibilityLabel("此任务的子任务")
            }
            .pocketSheet(item: $changeDetail, fraction: 0.8) { item in NavigationStack { ConversationChangeDetail(item: item) } }
            .task(id: model.generation) {
                #if DEBUG
                if let fixture = model.fixtureChildHistory(chat.key.thread) { timeline = fixture; loaded = true; return }
                #endif
                while !Task.isCancelled {
                    await load()
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                }
            }
    }
    @MainActor private func load(older: Bool = false) async {
        guard !reading else { return }
        reading = true; defer { reading = false }
        do {
            try Task.checkCancellation()
            guard model.online, model.computer?.id == chat.key.computer, let transport = model.connection else { throw PocketError.unavailable("连接这台电脑后会继续读取。") }
            let link = model.generation
            let runtime = model.runtimes.first { $0.id == chat.runtimeID && $0.online }
            let persisted = model.capabilities.contains("threads/history/read")
            let selectedSource = older ? source : HistoryReader.preferredSource(runtime: runtime, persistedAvailable: persisted)
            let known = older ? Set([timeline.items.first?.turnID].compactMap { $0 }) : Set(timeline.items.map(\.turnID))
            let page = try await HistoryReader.read(transport: transport, chat: chat, source: selectedSource, cursor: older ? next : .null,
                knownTurns: known, nativePaging: runtime?.supports("thread/turns/list") == true, persistedFallback: persisted)
            try Task.checkCancellation()
            guard model.generation == link, model.connection === transport, model.computer?.id == chat.key.computer else { throw PocketError.staleConnection }
            let merged = try HistoryMerge.apply(page, to: timeline, events: [], liveTurns: liveTurns, older: older)
            timeline = merged.timeline; liveTurns = merged.liveTurns; source = page.source
            if older || !merged.keptPrefix { next = page.next }
            loaded = true; failure = nil; failureSince = nil
        } catch is CancellationError {} catch {
            let now = Date(); if failureSince == nil { failureSince = now }
            if now.timeIntervalSince(failureSince ?? now) >= 8 { failure = PocketModel.friendly(error) }
        }
    }
}
