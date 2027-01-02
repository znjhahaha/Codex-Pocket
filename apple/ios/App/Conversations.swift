import Foundation
import PocketCore

extension PocketModel {
    func loadChats(more: Bool = false, search: String? = nil, archived: Bool? = nil) async throws {
        guard let computer else { return }
        if let search { directoryQuery = search }; if let archived { directoryArchived = archived }
        let query = directoryQuery, archive = directoryArchived
        var params: JSON = ["limit": 60, "search": .string(query), "archived": .bool(archive)]
        if more { guard !nextChats.isNull else { return }; params["cursor"] = nextChats }
        let reply = try await read("threads/list", params)
        guard directoryQuery == query, directoryArchived == archive, self.computer?.id == computer.id else { return }
        let incoming = reply["data"].array.compactMap { raw -> Chat? in
            let internalIDs = runtimes.flatMap { $0.raw["internalThreadIds"].array.map(\.string) }
            if internalIDs.contains(raw["id"].string) { return nil }
            return Chat(computer: computer.id, raw: raw.merging(["archived": .bool(archive)]), runtimes: runtimes)
        }
        if more { let ids = Set(chats.map(\.id)); chats += incoming.filter { !ids.contains($0.id) } }
        else { chats = incoming }
        nextChats = reply["nextCursor"]
        if query.isEmpty, !archive, let store { try await store.put(chats, bucket: "chats", key: computer.id) }
        if query.isEmpty, !archive { publishConversationShortcuts() }
    }
    func open(_ chat: Chat) async throws {
        await saveDrafts(); selection &+= 1; let ticket = selection
        invalidateHistory(); historyReaderEpoch = nil
        selected = chat; timeline = Timeline(); nextTurns = .null; queue = []; goal = nil; models = []; modes = []; edit = nil; historyLoading = true
        terminals = TerminalsState(); terminalsDirty = true
        resolvedPlans = []; dismissedPlans = []; planFeedback = nil; planAttempts = [:]; planModeRevision = 0
        let draftTicket = beginDraftRestoration(scope: chat.id)
        liveTurns = []; bufferedEvents = []
        pendingSettings = false
        attachmentDraft = AttachmentDraft(); historyError = nil
        if let store {
            let cached = try await store.get(Timeline.self, bucket: "timeline", key: chat.id)
            let savedSettings = try await store.get(SendSettings.self, bucket: "settings", key: chat.id) ?? SendSettings()
            let savedAttachments = try await store.readAttachmentDraft(scope: chat.id)
            let saved = try await store.get(JSON.self, bucket: "edit", key: chat.id)
            let savedDraft = try await store.readDraft(scope: chat.id)
            let savedReading = try await store.get(ReadingPosition.self, bucket: "reading", key: chat.id)
            let savedResolved = try await store.get([String].self, bucket: "planResolved", key: chat.id) ?? []
            let savedDismissed = try await store.get([String].self, bucket: "planDismissed", key: chat.id) ?? []
            let savedFeedback = try await store.get(PlanFeedbackDraft.self, bucket: "planFeedback", key: chat.id)
            let savedAttempts = try await store.get([String: JSON].self, bucket: "planAttempts", key: chat.id) ?? [:]
            guard ticket == selection else { return }
            readingPositions[chat.id] = readingPositions[chat.id] ?? savedReading
            timeline = cached ?? Timeline()
            resolvedPlans = Set(savedResolved); dismissedPlans = Set(savedDismissed); planAttempts = savedAttempts
            planFeedback = savedFeedback.flatMap { $0.chatKey == chat.key && $0.runtimeID == chat.runtimeID && !$0.revision.isEmpty ? $0 : nil }
            liveTurns.formUnion(timeline.observedTurns ?? Set(timeline.items.filter { !$0.complete }.map(\.turnID)))
            for envelope in bufferedEvents {
                let raw = envelope["cursor"].isNull ? envelope : envelope["cursor"]
                if timeline.cursor?.epoch != raw["epoch"].string || (timeline.cursor?.sequence ?? 0) < raw["sequence"].int {
                    timeline.apply(envelope["event"])
                    timeline.cursor = EventCursor(epoch: raw["epoch"].string, sequence: raw["sequence"].int)
                }
            }
            timeline = stoppedTimeline(timeline, chat: chat.key)
            publishDraft(savedDraft, ticket: draftTicket); settings = savedSettings
            publishAttachments(savedAttachments, scope: chat.id)
            if attachmentDraft != savedAttachments { try await store.saveAttachmentDraft(attachmentDraft, scope: chat.id) }
            guard ticket == selection else { return }
            if let saved, !saved.isNull {
                let item = TimelineItem(turnID: saved["turnId"].string, raw: saved["item"])
                edit = MessageEdit(item: item, text: saved["text"].string, preparation: saved["preparation"], reverted: saved["reverted"].bool, scope: chat.id,
                                   runtimeID: saved["runtimeId"].optionalString ?? chat.runtimeID,
                                   phase: EditPhase(rawValue: saved["phase"].string) ?? (saved["reverted"].bool ? .reverted : .prepared),
                                   revertCommandID: saved["revertCommandId"].optionalString, sendCommandID: saved["sendCommandId"].optionalString, requiresStatus: true)
            }
        } else { restoringDraft = nil }
        guard ticket == selection else { return }
        #if DEBUG
        // The reading fixture delivers the remote page from its menu after the reader has scrolled.
        if testFixture && ProcessInfo.processInfo.arguments.contains("reading-loading") { return }
        #endif
        historyLoading = false
        if online { try await refreshSelected() }
    }
    func closeChat() async { await saveDrafts(); selection &+= 1; invalidateHistory(); historyReaderEpoch = nil; selected = nil; timeline = Timeline(); goal = nil; edit = nil; historyLoading = false; bufferedEvents = []; liveTurns = []; terminals = TerminalsState(); terminalsDirty = true; resolvedPlans = []; dismissedPlans = []; planFeedback = nil; planAttempts = [:]; planModeRevision = 0 }
    /// Tells the computer which conversation is in front, so it holds only that one for this phone.
    func conversationShown(_ id: String) {
        visibleConversation = id
        if online { Task { await sendPresence() } }
    }
    func conversationHidden(_ id: String) {
        guard visibleConversation == id else { return }
        visibleConversation = nil
        if online { Task { await sendPresence() } }
    }
    func sendPresence() async {
        lastPresence = Date()
        guard online, capabilities.contains("push/presence") else { return }
        var presence: JSON = ["foreground": .bool(foreground)]
        if foreground, let selected, selected.id == visibleConversation { presence["threadId"] = .string(selected.key.thread) }
        _ = try? await read("push/presence", presence)
    }
    func invalidateHistory() {
        historyReadRevision &+= 1; historyVerifiedContext = nil; historyVersion = nil
    }
    func refreshSelected(refresh: Bool = false) async throws {
        guard let chat = selected else { return }
        try await loadHistory(refresh: refresh)
        guard selected?.id == chat.id else { return }
        if supports("threads/takeover"), chat.runtimeID.hasPrefix("history:") {
            let status = try await read("threads/takeover/status", chat.key.selector)
            if status["phase"].string == "absent", !outbox.contains(where: { $0.scope == chat.id && $0.state.unresolved }) {
                _ = try await mutate(WireAction("threads/takeover", chat.key.selector), scope: chat.id)
            }
        }
        if supports("thread/access/read") { try await refreshAccess() }
        try? await loadGoal()
        if edit != nil { try await reconcileEdit() }
        if models.isEmpty { try await loadCatalog() }
        try await loadQueue()
        if !chat.isCodex { await loadAgentMeta(chat) }
    }
    func loadHistory(older: Bool = false, refresh: Bool = false) async throws {
        guard let chat = selected, let transport = connection, !historyLoading else { return }
        let ticket = selection, link = generation, revision = historyReadRevision
        let context = HistoryReadContext(generation: link, runtime: chat.runtimeID, transport: ObjectIdentifier(transport))
        let runtime = runtimes.first { $0.id == chat.runtimeID && $0.online }
        let persistedAvailable = capabilities.contains("threads/history/read")
        let currentContext = historyVerifiedContext == context && historyError == nil
        let source = older || (refresh && currentContext && historySource == .persisted) ? historySource :
            HistoryReader.preferredSource(runtime: runtime, persistedAvailable: persistedAvailable)
        let verified = currentContext && historySource == source
        // Live native conversations are maintained by their ordered event stream.
        // Opening, explicit rereads, reconnects and resync still hydrate them.
        if refresh, !older, verified, historySource == .native { return }
        historyLoading = true; bufferedEvents = []; historyError = nil
        defer { if selection == ticket { historyLoading = false; bufferedEvents = [] } }
        do {
            if older, nextTurns.isNull { return }
            let knownTurns = older ? Set([timeline.items.first?.turnID].compactMap { $0 }) : Set(timeline.items.map(\.turnID))
            let page = try await HistoryReader.read(transport: transport, chat: chat, source: source,
                                                   cursor: older ? nextTurns : .null,
                                                   knownTurns: knownTurns,
                                                   nativePaging: runtime?.supports("thread/turns/list") == true,
                                                   persistedFallback: persistedAvailable,
                                                   refresh: refresh && verified && !older,
                                                   ifVersion: verified && historySource == .persisted ? historyVersion : nil,
                                                   previousEpoch: historySource == .persisted ? historyReaderEpoch : nil,
                                                   oldestKnownTurn: timeline.items.first?.turnID,
                                                   validate: { @MainActor [weak self] in
                                                       guard let self, self.selection == ticket, self.generation == link, self.connection === transport,
                                                             self.selected?.id == chat.id, self.selected?.runtimeID == chat.runtimeID,
                                                             self.historyReadRevision == revision else { throw PocketError.staleConnection }
                                                   })
            guard selection == ticket, generation == link, connection === transport, selected?.id == chat.id,
                  selected?.runtimeID == chat.runtimeID, historyReadRevision == revision else { throw PocketError.staleConnection }
            if page.notModified { return }
            let changedReader = historySource != page.source || historyReaderEpoch != page.readerEpoch
            let merged = try HistoryMerge.apply(page, to: timeline, events: bufferedEvents, liveTurns: liveTurns, older: older)
            timeline = stoppedTimeline(merged.timeline, chat: chat.key); liveTurns = merged.liveTurns
            if older || !merged.keptPrefix || changedReader { nextTurns = page.next }
            historySource = page.source
            if let store { try await store.put(timeline, bucket: "timeline", key: chat.id) }
            await observeFollows(chat.key, timeline: timeline)
            guard selection == ticket, generation == link, connection === transport, selected?.id == chat.id,
                  selected?.runtimeID == chat.runtimeID, historyReadRevision == revision else { throw PocketError.staleConnection }
            if !older {
                historyVerifiedContext = context; historyVersion = page.version
            } else if changedReader {
                historyVerifiedContext = nil; historyVersion = nil
            }
            historyReaderEpoch = page.readerEpoch
        } catch is CancellationError {
            throw CancellationError()
        } catch PocketError.staleConnection {
            throw PocketError.staleConnection
        } catch {
            try Task.checkCancellation()
            guard selection == ticket, generation == link, connection === transport, selected?.runtimeID == chat.runtimeID,
                  historyReadRevision == revision else { throw PocketError.staleConnection }
            let message = WireConnection.historyMessage(for: error)
            historyError = message; historyVerifiedContext = nil; historyVersion = nil
            throw PocketError.unavailable(message)
        }
    }
    func refreshAccess() async throws {
        guard let chat = selected else { return }; let ticket = selection
        let proof = try await read("thread/access/read", ["runtimeId": .string(chat.runtimeID), "threadId": .string(chat.key.thread)])
        guard selection == ticket else { return }
        access[chat.id] = proof
        if proof["phase"].string == "ready", proof["canSend"].bool,
           let runtime = runtimes.first(where: { $0.id == proof["ownerRuntimeId"].string && $0.storeID == chat.key.store && $0.online && $0.source == proof["mode"].string }) {
            var updated = chat; updated.runtimeID = runtime.id; updated.raw["conflict"] = false; selected = updated
            if let i = chats.firstIndex(where: { $0.id == chat.id }) { chats[i] = updated }
        }
    }
    func requireAccess(_ chat: Chat) async throws -> Chat {
        guard online, selected?.id == chat.id else { throw PocketError.staleConnection }
        if capabilities.contains("thread/access/read") {
            try await refreshAccess()
            guard let owned = selected, let proof = access[chat.id], proof["phase"].string == "ready", proof["canSend"].bool,
                  proof["ownerRuntimeId"].string == owned.runtimeID,
                  runtimes.contains(where: { $0.id == owned.runtimeID && $0.online && $0.storeID == owned.key.store && $0.source == proof["mode"].string }) else {
                throw PocketError.unavailable("电脑还未开放这段会话的控制，请在电脑上确认后继续。")
            }
            return owned
        }
        guard !chat.conflict, runtimes.contains(where: { $0.id == chat.runtimeID && $0.online && $0.storeID == chat.key.store }) else { throw PocketError.unavailable("会话运行端暂不可用。") }
        return chat
    }
    func loadCatalog() async throws {
        #if DEBUG
        if testFixture { return } // DebugFixtures already supplied the model and mode catalogs.
        #endif
        guard let chat = selected else { return }; let ticket = selection
        let saved = chat.runtimeID.hasPrefix("history:")
        func catalog(_ method: String) async throws -> JSON {
            if saved { return try await read("threads/catalog/read", chat.key.selector.merging(["method": .string(method), "params": [:]])) }
            return try await native(method, runtime: chat.runtimeID)
        }
        if saved ? capabilities.contains("threads/catalog/read") : supports("model/list") {
            let value = try await catalog("model/list"); guard ticket == selection else { return }
            models = value["data"].array.map(NativeModel.init)
        }
        if saved ? capabilities.contains("threads/catalog/read") : supports("collaborationMode/list") { let value = try await catalog("collaborationMode/list"); guard ticket == selection else { return }; modes = value["data"].array }
        if capabilities.contains(saved ? "threads/settings/read" : "thread/settings/read") {
            let raw = try await read(saved ? "threads/settings/read" : "thread/settings/read", saved ? chat.key.selector : ["runtimeId": .string(chat.runtimeID), "threadId": .string(chat.key.thread)])
            guard ticket == selection, !pendingSettings else { return }
            guard raw["threadId"].string == chat.key.thread, raw["known"].bool, saved || raw["runtimeId"].string == chat.runtimeID else { return }
            settings = SendSettings.parse(raw["settings"])
        }
    }
    func loadQueue() async throws {
        guard let chat = selected, supports("thread/queue/list") else { return }
        let ticket = selection; var cursor: JSON = .null, seen: Set<JSON> = [], entries: [JSON] = []
        repeat {
            var params: JSON = ["threadId": .string(chat.key.thread), "limit": 100]
            if !cursor.isNull { params["cursor"] = cursor }
            let value = try await native("thread/queue/list", params, runtime: chat.runtimeID)
            guard ticket == selection else { return }; entries += value["data"].array; cursor = value["nextCursor"]
            if !cursor.isNull, !seen.insert(cursor).inserted { throw PocketError.protocolFailure("queue_cursor") }
        } while !cursor.isNull
        queue = entries
    }
    func updateDraft(_ text: String) {
        let rebased = ReferenceDraft(text: draft, spans: draftReferences).editing(text, edit: nil)
        keepReferenceDraft(rebased)
    }
    func keepReferenceDraft(_ value: ReferenceDraft) {
        let text = value.text, references = value.spans
        draftReferences = references
        draft = text; draftRevision &+= 1; draftChanges &+= 1; draftTask?.cancel()
        guard let scope = selected?.id, let store else { return }
        guard restoringDraft?.scope != scope else { return }
        let revision = draftRevision
        draftTask = Task {
            do { try await Task.sleep(for: .milliseconds(200)); try await store.saveDraft(text, scope: scope, revision: revision, references: references) }
            catch is CancellationError {} catch { storageError = Self.friendly(error) }
        }
    }
    func updateAssistantDraft(_ text: String) {
        assistantDraft = text; assistantDraftRevision &+= 1; assistantDraftChanges &+= 1; assistantDraftTask?.cancel(); let scope = assistantScope
        guard let store else { return }
        guard restoringAssistantDraftScope != scope else { return }
        let revision = assistantDraftRevision
        assistantDraftTask = Task {
            do { try await Task.sleep(for: .milliseconds(200)); try await store.saveDraft(text, scope: scope, revision: revision) }
            catch is CancellationError {} catch { storageError = Self.friendly(error) }
        }
    }
    func saveDrafts() async {
        do { try await persistDrafts() } catch { storageError = Self.friendly(error) }
    }
    func persistDrafts() async throws {
        draftTask?.cancel(); assistantDraftTask?.cancel()
        guard let store else { return }
        let pending = restoringDraft, window = selection
        let chat: Chat? = selected.flatMap { restoringDraft?.scope == $0.id ? nil : $0 }
        let text = draft, revision = draftRevision, savedSettings = settings, references = draftReferences
        let attachments = attachmentDraft
        let assistantText = assistantDraft, assistantRevision = assistantDraftRevision
        let savedAssistantScope = assistant.known && restoringAssistantDraftScope != assistantScope ? assistantScope : nil
        let savedEdit = edit.map { ($0.scope, editRecord($0)) }
        // Closing can overtake the initial read. Flush new words and selections
        // without publishing the still-unloaded settings and attachments.
        if let pending, pending.scope == selected?.id, pending.changes != draftChanges {
            let saved = try await store.readDraft(scope: pending.scope)
            if selection == window, selected?.id == pending.scope {
                if restoringDraft == pending {
                    draftRevision = max(draftRevision, saved.revision, draftAcceptanceFloor[pending.scope] ?? 0) &+ 1
                }
                try await store.saveDraft(draft, scope: pending.scope, revision: draftRevision, references: draftReferences)
            }
        }
        if let chat {
            try await store.saveDraft(text, scope: chat.id, revision: revision, references: references)
            try await store.put(savedSettings, bucket: "settings", key: chat.id)
            try await store.saveAttachmentDraft(attachments, scope: chat.id)
        }
        if let savedAssistantScope { try await store.saveDraft(assistantText, scope: savedAssistantScope, revision: assistantRevision) }
        if let savedEdit { try await store.saveEdit(savedEdit.1, scope: savedEdit.0) }
    }
    func createChat(runtime: Runtime, cwd: String, project: String?, register: Bool = false, makeDirectory: Bool = false) async throws {
        guard let owner = computer?.id else { throw PocketError.staleConnection }
        let ticket = generation
        func check() throws {
            try Task.checkCancellation()
            guard generation == ticket, computer?.id == owner else { throw PocketError.staleConnection }
        }
        let thread = try await ProjectCreation.create(runtime: runtime, directory: cwd, project: project, register: register, makeDirectory: makeDirectory,
            read: { method, params in
                try check(); let value = try await self.native(method, params, runtime: runtime.id); try check(); return value
            }, write: { method, params in
                try check(); let value = try await self.mutate(Payloads.native(runtime: runtime.id, method: method, params: params), scope: "global"); try check(); return value
            })
        try check()
        let chat = Chat(key: ThreadKey(computer: owner, store: runtime.storeID, thread: thread["id"].string), runtimeID: runtime.id, raw: thread)
        applyAgentMeta(chat, ["thread": thread])
        chats.insert(chat, at: 0); try await open(chat)
    }
    func projects(runtime: Runtime) async throws -> [JSON] {
        let ticket = generation, owner = computer?.id
        var all: [JSON] = [], cursor: JSON = .null, seen: Set<JSON> = []
        repeat {
            try Task.checkCancellation()
            guard ticket == generation, owner == computer?.id else { throw PocketError.staleConnection }
            var params: JSON = ["limit": 100]; if !cursor.isNull { params["cursor"] = cursor }
            let value = try await native("project/list", params, runtime: runtime.id)
            guard ticket == generation, owner == computer?.id else { throw PocketError.staleConnection }
            all += value["data"].array; cursor = value["nextCursor"]
            if !cursor.isNull, !seen.insert(cursor).inserted { throw PocketError.protocolFailure("project_cursor") }
        } while !cursor.isNull
        return all
    }
    func togglePin(_ chat: Chat) async throws {
        guard let computer else { return }
        if !pinned.insert(chat.id).inserted { pinned.remove(chat.id) }
        try await store?.put(pinned, bucket: "pins", key: computer.id)
    }
}
