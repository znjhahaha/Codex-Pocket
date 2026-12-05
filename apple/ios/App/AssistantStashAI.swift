import Foundation
import Combine
import PocketCore
import WidgetKit

struct StashAIChange: Equatable {
    let id = UUID()
    let before: StashNote
    let after: StashNote
}
struct StashAIMessage: Identifiable {
    let id = UUID()
    let note: Int
    let text: String
}

/// One queue owner survives editor dismissal and the switch to another home page.
@MainActor final class StashAIController: ObservableObject {
    static let shared = StashAIController()
    @Published private(set) var jobs: [StashAIJob] = []
    @Published private(set) var running: String?
    @Published private(set) var undoHistory = StashAIUndoHistory()
    @Published private(set) var changes: [Int: StashAIChange] = [:]
    @Published private(set) var messages: [StashAIMessage] = []
    @Published private(set) var selectedModel: String?
    private weak var owner: PocketModel?
    private var subscription: AnyCancellable?
    private var noteSubscription: AnyCancellable?
    private var worker: Task<Void, Never>?
    private var wakeAgain = false
    private var invalidated: Set<String> = []
    private var drafts: [Int: (body: String, title: String)] = [:]
    private var loadedStore: PocketStore?

    func bind(_ model: PocketModel) {
        guard owner !== model else { wake(); return }
        owner = model
        subscription = model.$online.combineLatest(model.$capabilities, model.$runtimes)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.wake() }
        noteSubscription = model.$notes.sink { [weak self] notes in self?.undoHistory.reconcile(notes) }
        wake()
    }
    func pending(_ id: Int) -> [StashAIJob] { jobs.filter { $0.note == id } }
    func edited(_ id: Int, body: String, title: String) {
        drafts[id] = (body, title)
        undoHistory.edited(id, body: body, title: title)
        for job in pending(id) where job.body != body || (job.title ?? "") != title { invalidated.insert(job.id) }
    }
    func closeEditor(_ id: Int) { drafts.removeValue(forKey: id) }
    func dismiss(_ id: UUID) { messages.removeAll { $0.id == id } }
    func enqueue(note: StashNote, action: StashAIAction, selection: NSRange?) async throws {
        guard let store = owner?.store else { throw PocketError.storage("unavailable") }
        _ = try await store.enqueueStashAI(StashAIJob(note: note, action: action, selection: selection))
        jobs = try await store.stashAIJobs(); wake()
    }
    func cancel(_ id: String) async throws {
        guard running != id, let store = owner?.store else { return }
        try await store.removeStashAI(id); jobs = try await store.stashAIJobs()
    }
    func chooseModel(_ value: String?) async throws {
        guard let store = owner?.store else { throw PocketError.storage("unavailable") }
        try await store.put(value ?? "", bucket: "stashAI", key: "model")
        selectedModel = value
    }
    func undo(_ id: Int) async throws {
        guard let model = owner, let store = model.store, let record = undoHistory[id] else { return }
        if let draft = drafts[id], !record.matchesDraft(body: draft.body, title: draft.title) {
            undoHistory.discard(record); return
        }
        let after = try await store.undoStashAI(record)
        undoHistory.discard(record)
        try await refresh(model, store: store)
        // A rejected stale undo still brings an unchanged editor up to the saved
        // version; a locally edited draft fails the editor's comparison and stays.
        if let latest = model.notes.first(where: { $0.id == id }), after == nil || latest == after {
            changes[id] = StashAIChange(before: record.expected, after: latest)
        }
    }
    private func wake() {
        if worker != nil { wakeAgain = true; return }
        guard let model = owner, let store = model.store else { return }
        worker = Task { [weak self] in
            guard let self else { return }
            var paused = false
            defer {
                self.worker = nil; self.running = nil
                let again = self.wakeAgain; self.wakeAgain = false
                if again && !paused { self.wake() }
            }
            do {
                if self.loadedStore !== store {
                    self.jobs = try await store.stashAIJobs()
                    let saved = try await store.get(String.self, bucket: "stashAI", key: "model")
                    self.selectedModel = saved.flatMap { $0.isEmpty ? nil : $0 }
                    self.loadedStore = store
                }
                while model.online, !Task.isCancelled {
                    self.jobs = try await store.stashAIJobs()
                    guard let job = self.jobs.first else { return }
                    self.running = job.id
                    do {
                        let latest = try await store.notes().first { $0.id == job.note }
                        let stale = self.isStale(job) || latest.map { !job.matches($0) } == true
                        let result = latest == nil || stale ? "" : try await model.requestStashAI(job, selectedModel: self.selectedModel)
                        let outcome = try await store.applyStashAI(job, result: result, invalidated: stale || self.isStale(job))
                        switch outcome {
                        case let .applied(before, after):
                            self.undoHistory.remember(before: before, after: after)
                            self.changes[job.note] = StashAIChange(before: before, after: after)
                            try await self.refresh(model, store: store)
                        case let .failed(reason): self.messages.append(StashAIMessage(note: job.note, text: job.action.label + "：" + reason))
                        case .retry, .unchanged: break
                        }
                        self.invalidated.remove(job.id)
                    } catch is CancellationError { paused = true; return }
                    catch {
                        if !model.online || error as? PocketError == .staleConnection || (error as? DefiniteRejection)?.code == "offline" { paused = true; return }
                        // A request's failure removes only that job. Uncertain uploads remain
                        // in the existing outbox and cannot be submitted a second time.
                        try await store.removeStashAI(job.id)
                        self.messages.append(StashAIMessage(note: job.note, text: job.action.label + "：" + PocketModel.friendly(error)))
                    }
                    self.running = nil
                    self.jobs = try await store.stashAIJobs()
                }
            } catch { paused = true; model.storageError = PocketModel.friendly(error) }
        }
    }
    private func isStale(_ job: StashAIJob) -> Bool {
        invalidated.contains(job.id) || drafts[job.note].map { $0.body != job.body || $0.title != (job.title ?? "") } == true
    }
    private func refresh(_ model: PocketModel, store: PocketStore) async throws {
        model.notes = try await store.notes()
        WidgetCenter.shared.reloadAllTimelines(); await ReminderService.sync(notes: model.notes)
    }
}

extension PocketModel {
    var stashAIAvailable: Bool { online && capabilities.contains("stash/ai") }
    func stashAIModels() async throws -> [NativeModel] {
        guard let runtime = StashAI.runtime(runtimes, capabilities: capabilities, method: "model/list") else { return [] }
        return try await native("model/list", ["limit": 100], runtime: runtime.id)["data"].array
            .filter { !$0["hidden"].bool }.map(NativeModel.init)
    }
    func requestStashAI(_ job: StashAIJob, selectedModel: String?) async throws -> String {
        guard online, let computer, let store else { throw DefiniteRejection(code: "offline") }
        guard capabilities.contains("stash/ai") else { throw PocketError.unavailable("电脑端版本还不支持灵感的 AI 整理，请先更新电脑端") }
        let ticket = generation, owner = computer.id
        func check() throws {
            guard self.generation == ticket, self.computer?.id == owner else { throw PocketError.staleConnection }
        }
        var images: [JSON] = []
        if job.start == nil {
            let files = StashText.attachments(job.body).filter { $0.image && ["png", "jpg", "jpeg", "webp"].contains(URL(fileURLWithPath: $0.path).pathExtension.lowercased()) }
            for file in files {
                if images.count == 8 { break }
                guard let url = try? await store.assetURL(file.path), FileManager.default.fileExists(atPath: url.path),
                      let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 5 * 1024 * 1024 else { continue }
                let data = try Data(contentsOf: url)
                guard let captured = try? AssistantAttachments.captured(data, name: file.name), captured.input["mime"].string != "text/plain" else { continue }
                try check()
                let scope = "stash-ai-upload:\(owner):\(job.id):\(file.path)"
                let previous = try await store.outbox(computer: owner).last { $0.scope == scope && $0.method == "attachment/upload" }
                let reply: JSON
                if let previous, previous.state == .accepted, let receipt = previous.result { reply = receipt }
                else if let previous, previous.state.unresolved || previous.state == .waiting { throw PocketError.uncertain(previous.id) }
                else { reply = try await mutate(WireAction("attachment/upload", ["name": .string(file.name), "mime": captured.input["mime"], "base64": .string(data.base64EncodedString())]), scope: scope) }
                try check()
                if let id = reply["attachmentId"].optionalString, !id.isEmpty { images.append(.string(id)) }
            }
        }
        var params: JSON = ["action": .string(job.action.rawValue), "text": .string(job.text)]
        if !images.isEmpty { params["images"] = .array(images) }
        if let selectedModel { params["model"] = .string(selectedModel) }
        if let runtime = StashAI.runtime(runtimes, capabilities: capabilities) { params["runtimeId"] = .string(runtime.id) }
        try check()
        return try await read("stash/ai", params, timeout: 180_000)["text"].string
    }
}
