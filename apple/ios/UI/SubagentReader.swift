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
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if !next.isNull {
                        Button("更早的消息") { Task { await load(older: true) } }.buttonStyle(PocketButtonStyle()).disabled(reading)
                    }
                    if let failure { Text(failure).foregroundStyle(PColor.muted).font(.footnote) }
                    if timeline.items.isEmpty {
                        if loaded { PocketEmpty(icon: "person.2", title: "子任务还没有消息", detail: "这里会显示它的工作进展。") }
                        else { QuietWorking().frame(maxWidth: .infinity, minHeight: 120) }
                    }
                    ForEach(timeline.items) { item in childRow(item).id(item.id) }
                    if timeline.activeTurn != nil { QuietWorking() }
                    Color.clear.frame(height: 1).id("child-bottom").onAppear { follow = true }.onDisappear { follow = false }
                }.padding(20)
            }.background(PColor.background)
                .onChange(of: timeline.items.last?.text) { _, _ in if follow { proxy.scrollTo("child-bottom", anchor: .bottom) } }
                .onChange(of: timeline.items.count) { previous, _ in if previous == 0 || follow { proxy.scrollTo("child-bottom", anchor: .bottom) } }
        }.navigationTitle(chat.title).navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .tabBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { SubagentsView(parent: chat, observed: timeline) } label: { Image(pocket: "person.2") }.accessibilityLabel("此任务的子任务")
                }
            }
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
    @ViewBuilder private func childRow(_ item: TimelineItem) -> some View {
        if item.kind == "userMessage" {
            HStack {
                Spacer(minLength: 30)
                VStack(alignment: .leading, spacing: 10) {
                    Text(StashText.displayed(item.text)).textSelection(.enabled)
                    ForEach(item.media, id: \.["mediaId"]) { RemoteMediaView(media: $0, chat: chat) }
                }.padding(15).background(PColor.fill, in: RoundedRectangle(cornerRadius: 21))
            }
        } else if item.kind == "agentMessage" || item.kind == "plan" {
            MarkdownView(text: item.text)
        } else if !item.text.isEmpty || !item.diff.isEmpty || !item.media.isEmpty {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 10) {
                    if !item.diff.isEmpty { CodeBlock(text: item.diff, language: "diff") }
                    else if item.kind == "commandExecution" { CodeBlock(text: item.text, language: "shell") }
                    else { MarkdownView(text: item.text) }
                    ForEach(item.media, id: \.["mediaId"]) { RemoteMediaView(media: $0, chat: chat) }
                }.padding(.top, 10)
            } label: { Text(item.activityTitle).font(.subheadline).foregroundStyle(PColor.muted) }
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

extension PocketModel {
    func childMedia(_ media: JSON, chat: Chat) async throws -> Data {
        let link = generation
        guard computer?.id == chat.key.computer, !media["mediaId"].string.isEmpty,
              ["ready", "recoverable"].contains(media["status"].string),
              media["runtimeId"].isNull || media["runtimeId"].string == chat.runtimeID else { throw PocketError.protocolFailure("media_scope") }
        var accumulator = MediaAccumulator(id: media["mediaId"].string)
        while !accumulator.complete {
            try Task.checkCancellation()
            guard generation == link, computer?.id == chat.key.computer else { throw PocketError.staleConnection }
            let params: JSON = ["runtimeId": .string(chat.runtimeID), "threadId": .string(chat.key.thread), "turnId": media["turnId"], "itemId": media["itemId"], "mediaId": media["mediaId"], "offset": .integer(Int64(accumulator.data.count)), "maxBytes": 196608]
            let chunk = try await read("thread/media/read", params)
            guard generation == link, computer?.id == chat.key.computer else { throw PocketError.staleConnection }
            try accumulator.append(chunk)
        }
        return accumulator.data
    }
}
