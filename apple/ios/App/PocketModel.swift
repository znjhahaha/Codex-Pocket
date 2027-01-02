import SwiftUI
import UIKit
import PocketCore
import WidgetKit

@MainActor
final class PocketModel: ObservableObject {
    @Published var computers: [PairedComputer] = []
    @Published var devices: [PairedDevice] = []
    @Published var computer: PairedComputer?
    @Published var online = false
    @Published var connectingSince: Date?
    @Published var routeFallback: String?
    @Published var error: String?
    @Published var storageError: String?
    @Published var runtimes: [Runtime] = []
    @Published var capabilities: Set<String> = []
    @Published var chats: [Chat] = []
    @Published var nextChats: JSON = .null
    @Published var selected: Chat?
    @Published var timeline = Timeline()
    @Published var nextTurns: JSON = .null
    @Published var historyLoading = false
    @Published var historyError: String?
    @Published var draft = ""
    @Published var draftReferences: [ReferenceSpan] = []
    #if DEBUG
    var referenceFixture: ReferenceFixture?
    var galleryFixture: GalleryFixture?
    #endif
    @Published var assistantDraft = ""
    @Published var settings = SendSettings()
    @Published var models: [NativeModel] = []
    @Published var modes: [JSON] = []
    @Published var pinned: Set<String> = []
    @Published var queue: [JSON] = []
    @Published var goal: JSON?
    /// Followed tasks by `Follow.id`: the task center's records for the paired computer.
    @Published var follows: [String: Follow] = [:]
    /// The followed task the composer's next message continues, when one was chosen in the task center.
    @Published var taskNext: Follow?
    @Published var taskCenterOpen = false
    /// The other coding agents this computer knows (`agents/list`); empty with a helper that hosts none.
    @Published var agents: [AgentInfo] = []
    /// What each conversation with another agent offers as modes, as read or told on this connection.
    @Published var agentModes: [ThreadKey: AgentModes] = [:]
    @Published var agentModePending: Set<ThreadKey> = []
    /// What each conversation with another agent takes after a slash, as read or told on this connection.
    @Published var agentCommands: [ThreadKey: [AgentCommand]] = [:]
    /// Conversations handed on to, or given a task by, another (`collab/list`), in the order they were begun.
    @Published var collab: [CollabLink] = []
    /// A hand-over or a task asked for from this phone is being begun on the computer.
    @Published var collabPending = false
    /// The teams as the computer keeps them (`team/list`), one per lead conversation, and the ones kept to be used again.
    @Published var teamRooms: [TeamRoom] = []
    @Published var teamTemplates: [TeamTemplate] = []
    /// What each member of the open conversation's team says and does, by its own conversation, kept beside the lead's.
    @Published var memberTimelines: [ThreadKey: PocketCore.Timeline] = [:]
    /// What the reader said to members that their own conversations have yet to tell of.
    @Published var teamOutgoing: [TeamOutgoing] = []
    /// A team change asked for from this phone is being made on the computer.
    @Published var teamPending = false
    @Published var approvals: [PendingApproval] = []
    @Published var outbox: [OutboxEntry] = []
    /// Commands the open conversation left running: Codex's own list where the computer gives one, otherwise its rows.
    @Published var terminals = TerminalsState()
    /// A command began or ended, or a turn did: the list of running terminals is read again on the next beat.
    var terminalsDirty = true
    /// Rows of the commands the reader stopped from the terminals panel, newest last; kept so they never read as failures.
    var stoppedTerminals: [StoppedTerminalRow] = []
    /// Plan revisions already acted on (implemented, or answered with changes) in the open conversation.
    @Published var resolvedPlans: Set<String> = []
    /// Plan revisions the reader skipped in the open conversation: the dock stays away, the card can reopen it.
    @Published var dismissedPlans: Set<String> = []
    /// The open conversation's feedback on its proposed plan, being written or waiting to be sent.
    @Published var planFeedback: PlanFeedbackDraft?
    /// Plan submissions that are journaled: revision → `{"command": id, "feedback": bool, "text": submitted words}`.
    var planAttempts: [String: JSON] = [:]
    /// Bumped whenever the mode changes for a plan, so leaving the feedback editor only restores its own change.
    var planModeRevision: Int64 = 0
    @Published var assistant = AssistantState()
    @Published var notes: [StashNote] = []
    @Published var busy: Set<String> = []
    @Published var tab = 0
    @Published var openCapture = false
    @Published var openNote: Int?
    @Published var attachmentDraft = AttachmentDraft()
    var attachmentInputs: [JSON] { attachmentDraft.items.map(\.input) }
    var acceptedAttachments: [String: Set<String>] = [:]
    var readingPositions: [String: ReadingPosition] = [:]
    @Published var edit: MessageEdit?
    var store: PocketStore?
    var connection: WireConnection?
    var generation: UInt64 = 0
    var selection: UInt64 = 0
    var cursors: [String: EventCursor] = [:]
    var access: [String: JSON] = [:]
    var connectionTask: Task<Void, Never>?
    var pollingTask: Task<Void, Never>?
    var directTask: Task<Void, Never>?
    var nextDirectAttempt = Date.distantPast
    @Published var activeRoute: String?
    @Published var migratingRoute = false
    var draftTask: Task<Void, Never>?
    var assistantDraftTask: Task<Void, Never>?
    var bufferedEvents: [JSON] = []
    var liveTurns: Set<String> = []
    var historySource: HistorySource = .persisted
    var historyVersion: String?
    var historyReaderEpoch: String?
    struct HistoryReadContext: Equatable {
        let generation: UInt64
        let runtime: String
        let transport: ObjectIdentifier
    }
    var historyVerifiedContext: HistoryReadContext?
    var historyReadRevision: UInt64 = 0
    var foreground = true
    /// The conversation whose page is open. The computer keeps a conversation loaded for this phone only while
    /// it is named in `push/presence`; one merely chosen last, with the list in front, is given back.
    var visibleConversation: String?
    var lastPresence = Date.distantPast
    var directoryQuery = ""
    var directoryArchived = false
    var syncing = false
    var draining = false
    var assistantLoading = false
    var resumedHandoffs: Set<String> = []
    var notificationToken: String?
    var pendingPush: PendingPushRoute?
    var lastAssistantFailure: Date?
    var testFixture = false
    var pendingSettings = false
    var draftRevision: UInt64 = 0
    var assistantDraftRevision: UInt64 = 0
    var draftAcceptanceFloor: [String: UInt64] = [:]
    var draftChanges: UInt64 = 0
    var assistantDraftChanges: UInt64 = 0
    var restoringDraft: DraftRestoreTicket?
    var restoringAssistantDraftScope: String?
    var reconcilingEdit = false
    @Published var initialized = false
    var pushRegistering = false
    var nextPushAttempt: [String: Date] = [:]
    var routesReadAt = Date.distantPast

    struct MessageEdit {
        var item: TimelineItem
        var text: String
        var preparation: JSON
        var reverted = false
        var scope: String
        var runtimeID: String = ""
        var phase: EditPhase = .prepared
        var revertCommandID: String?
        var sendCommandID: String?
        var requiresStatus = false
        var canSubmit: Bool { !requiresStatus && (phase == .prepared || phase == .reverted) }
    }
    var unresolved: Bool { outbox.contains { $0.state.unresolved && ($0.scope == selected?.id || $0.scope == "global") } }
    var selectedRuntime: Runtime? { runtimes.first { $0.id == selected?.runtimeID } }
    var assistantScope: String { (try? JSON.array([.string(computer?.id ?? ""), .string(assistant.identity), .string(assistant.conversation)]).encoded()) ?? "" }
    var offlineLabel: String? {
        guard !online, let date = connectingSince, Date().timeIntervalSince(date) >= 8 else { return nil }
        return "电脑暂时离线，正在重新连接"
    }
    var canSend: Bool { online && selected != nil && !unresolved && !historyLoading && edit == nil }
    var canSendAssistant: Bool { assistant.known && assistant.failure == nil && !busy.contains("assistant-switch") }
    func supports(_ method: String, runtime: Runtime? = nil) -> Bool {
        capabilities.contains(method) || (runtime ?? selectedRuntime)?.supports(method) == true
    }
    func run(_ key: String = UUID().uuidString, operation: @escaping @MainActor () async throws -> Void) {
        guard !busy.contains(key) else { return }; busy.insert(key)
        Task {
            defer { busy.remove(key) }
            do { try await operation() }
            catch is CancellationError {}
            catch PocketError.staleConnection {}
            catch PocketError.uncertain(_) { try? await reconcileCommands() }
            catch { self.error = Self.friendly(error) }
        }
    }
    static func friendly(_ error: Error) -> String {
        if let error = error as? PocketError { return error.localizedDescription }
        if let error = error as? DefiniteRejection { return error.localizedDescription }
        if let message = WireConnection.message(for: error) { return message }
        return "暂时无法完成，输入和已保存的资料仍在。请稍后重试。"
    }
    func initialize() async {
        do {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-fixture") { try await initializeFixture(); initialized = true; return }
            #endif
            store = try AppStorageLocation.store()
            computers = try KeychainStore.load()
            notes = try await store!.notes()
            let selectedID = UserDefaults.standard.string(forKey: "selected-computer")
            if let chosen = computers.first(where: { $0.id == selectedID }) ?? computers.first { try await chooseComputer(chosen) }
            initialized = true
        } catch { storageError = Self.friendly(error) }
    }
    func chooseComputer(_ next: PairedComputer) async throws {
        await stopConnection()
        await saveDrafts()
        selection &+= 1
        computer = next; selected = nil; timeline = Timeline(); assistant = AssistantState(); access = [:]; devices = []
        agents = []; agentModes = [:]; agentModePending = []; agentCommands = [:]; collab = []; collabPending = false
        teamRooms = []; teamTemplates = []; memberTimelines = [:]; teamOutgoing = []; teamPending = false
        edit = nil; liveTurns = []; bufferedEvents = []; historyLoading = false
        resolvedPlans = []; dismissedPlans = []; planFeedback = nil; planAttempts = [:]; planModeRevision = 0
        draft = ""; draftReferences = []; draftRevision = 0; assistantDraft = ""; assistantDraftRevision = 0
        attachmentDraft = AttachmentDraft()
        UserDefaults.standard.set(next.id, forKey: "selected-computer")
        if let store {
            chats = try await store.get([Chat].self, bucket: "chats", key: next.id) ?? []
            publishConversationShortcuts()
            pinned = try await store.get(Set<String>.self, bucket: "pins", key: next.id) ?? []
            follows = try await store.get([String: Follow].self, bucket: "follows", key: next.id) ?? [:]
            taskNext = nil
            cursors = try await store.get([String: EventCursor].self, bucket: "cursors", key: next.id) ?? [:]
            assistant = try await store.get(AssistantState.self, bucket: "assistant", key: next.id) ?? AssistantState()
            assistant.raw["fresh"] = false
            try await restoreAssistantDraft()
            try await store.recoverInterrupted(computer: next.id)
            outbox = try await store.outbox(computer: next.id)
            stoppedTerminals = (try await store.get([String].self, bucket: "stoppedTerminals", key: next.id) ?? []).map(StoppedTerminalRow.fromPreference)
        }
        terminals = TerminalsState(); terminalsDirty = true
        startConnection()
    }
    func pair(text: String, ssh: JSON? = nil, deviceName: String? = nil) async throws {
        let code = try PairingCode(text: text)
        let client = WireConnection()
        var config = code.config
        if let ssh { config["ssh"] = ssh }
        do {
            try await client.connect(config: config)
            let reply = try await client.request(method: "pair", params: ["pairingToken": .string(code.token), "deviceId": .string(UUID().uuidString), "deviceName": .string(deviceName ?? UIDevice.current.name)], commandID: nil)
            var saved = try PairedComputer(code: code, reply: reply); saved.config = config.merging(["computerId": .string(saved.id)])
            let next = computers.filter { $0.id != saved.id } + [saved]
            try KeychainStore.save(next); computers = next
            await client.disconnect(); try await chooseComputer(saved)
        } catch { await client.disconnect(); throw error }
    }
    func forget(_ saved: PairedComputer) async throws {
        let remaining = computers.filter { $0.id != saved.id }
        try KeychainStore.save(remaining); computers = remaining
        await ConversationRecapController.removeRecords(computerID: saved.id, store: store)
        await forgetFollows(computer: saved.id)
        if computer?.id == saved.id {
            await saveDrafts(); await stopConnection(); selection &+= 1
            computer = nil; chats = []; selected = nil; timeline = Timeline(); assistant = AssistantState(); devices = []
            edit = nil; draft = ""; draftReferences = []; assistantDraft = ""; outbox = []; capabilities = []; liveTurns = []
            follows = [:]; taskNext = nil
            agents = []; agentModes = [:]; agentModePending = []; agentCommands = [:]; collab = []; collabPending = false
            teamRooms = []; teamTemplates = []; memberTimelines = [:]; teamOutgoing = []; teamPending = false
            attachmentDraft = AttachmentDraft(); historyLoading = false
            terminals = TerminalsState(); terminalsDirty = true; stoppedTerminals = []
            resolvedPlans = []; dismissedPlans = []; planFeedback = nil; planAttempts = [:]; planModeRevision = 0
            if let next = remaining.first { try await chooseComputer(next) }
        }
    }
    func setForeground(_ value: Bool) async {
        let returningOffline = value && !foreground && !online
        foreground = value
        if testFixture { return }
        if value {
            // Time spent disconnected in the background is not a failed foreground
            // attempt. Start the grace window when the user actually returns, before
            // storage work can delay the first connection attempt.
            if returningOffline { connectingSince = Date() }
            consumeIntentDestination()
            if let store { do { notes = try await store.notes() } catch { storageError = Self.friendly(error) } }
            startConnection()
        } else {
            await saveDrafts()
            await sendPresence()
            await stopConnection()
        }
    }
    func stopConnection() async {
        edit?.requiresStatus = true
        generation &+= 1; connectionTask?.cancel(); connectionTask = nil; pollingTask?.cancel(); pollingTask = nil
        let old = connection; connection = nil; online = false; approvals = []; access = [:]
        activeRoute = nil; routeFallback = nil
        await old?.disconnect()
    }
    func startConnection() {
        guard !testFixture, foreground, computer != nil, connectionTask == nil else { return }
        connectingSince = connectingSince ?? Date()
        connectionTask = Task { [weak self] in await self?.connectionLoop() }
    }
    func connectionLoop() async {
        var attempts = 0
        while !Task.isCancelled, foreground, let paired = computer {
            edit?.requiresStatus = true
            generation &+= 1; let ticket = generation, client = WireConnection(); connection = client
            do {
                try await client.connect(config: paired.config)
                let hello = try await client.request(method: "hello", params: paired.hello, commandID: nil)
                guard generation == ticket, !Task.isCancelled else { throw CancellationError() }
                try paired.verifyHello(hello)
                try persistRouteDirectory(hello, computerID: paired.id); routesReadAt = Date()
                runtimes = hello["runtimes"].array.map(Runtime.init)
                capabilities = Set(hello["capabilities"].array.map(\.string)); access = [:]
                agentModes = [:]; agentModePending = []; agentCommands = [:]; collabPending = false
                teamPending = false; memberTimelines = [:]
                if !capabilities.contains(CodingAgents.capability) { agents = [] }
                try await synchronize(); online = true; connectingSince = nil; attempts = 0
                // Other agents, their conversations' links and teams: read after the first sync, never holding event delivery.
                Task { [weak self] in await self?.refreshAgents(); await self?.refreshCollab(); await self?.refreshTeams() }
                await sendPresence()
                activeRoute = await client.routeKind(); routeFallback = nil; nextDirectAttempt = .distantPast
                guard generation == ticket, connection === client, foreground else { throw CancellationError() }
                pollingTask?.cancel()
                pollingTask = Task { [weak self] in await self?.poll(ticket: ticket) }
                while generation == ticket, foreground, !Task.isCancelled {
                    guard let active = connection else { throw PocketError.staleConnection }
                    do {
                        if let event = try await active.nextEvent(), generation == ticket, connection === active { try await receive(event) }
                    } catch {
                        if generation == ticket, connection !== active { continue }
                        throw error
                    }
                }
            } catch is CancellationError { await client.disconnect(); return }
            catch {
                if generation != ticket { await client.disconnect(); return }
                online = false; activeRoute = nil; routeFallback = nil; access = [:]; approvals = []; connectingSince = connectingSince ?? Date()
                agentModes = [:]; agentModePending = []; agentCommands = [:]; collabPending = false; teamPending = false
                pollingTask?.cancel(); pollingTask = nil
                await connection?.disconnect()
            }
            if Task.isCancelled || !foreground { return }
            attempts += 1
            do { try await Task.sleep(for: .seconds(min(30, 1 << min(attempts, 5)))) } catch { return }
        }
    }
    func read(_ method: String, _ params: JSON = [:], timeout: UInt32 = 15_000) async throws -> JSON {
        #if DEBUG
        if let fixture = try usageFixtureReply(method, params: params) { return fixture }
        #endif
        guard let client = connection else { throw PocketError.unavailable("连接电脑后可继续。") }
        let ticket = generation
        let value = try await client.request(method: method, params: params, commandID: nil, timeout: timeout)
        guard ticket == generation, connection === client else { throw PocketError.staleConnection }
        return value
    }
    func native(_ method: String, _ params: JSON = [:], runtime: String? = nil) async throws -> JSON {
        guard let id = runtime ?? selected?.runtimeID else { throw PocketError.unavailable("请选择运行端。") }
        return try await read("codex/request", ["runtimeId": .string(id), "method": .string(method), "params": params])
    }
    func poll(ticket: UInt64) async {
        var tick = 0
        while ticket == generation, foreground, !Task.isCancelled {
            do {
                if tick % 5 == 0 { try await loadChats(); try await reconcileCommands() }
                if Date().timeIntervalSince(lastPresence) >= 15 { await sendPresence() }
                if Date().timeIntervalSince(routesReadAt) >= 60 { try await refreshRouteDirectory() }
                if supports("assistant.v1") { try await loadAssistant(); try await drainAssistant() }
                if selected != nil, !historyLoading, tick % 3 == 0 { try await refreshSelected(refresh: true) }
                if let token = notificationToken { try await registerPush(token) }
                if pendingPush != nil { try await routePendingPush() }
                if selected != nil { await terminalsBeat() }
                considerDirectRoute()
            } catch is CancellationError { return }
            catch PocketError.staleConnection { if generation != ticket { return } }
            catch { /* The foreground connection keeps reading; a delayed reply is not an alarm. */ }
            tick += 1
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }
    func synchronize(refreshHistory: Bool = false) async throws {
        guard !syncing else { return }; syncing = true; defer { syncing = false }
        let before = cursors
        let value = try await read("sync", ["cursors": .object(before.mapValues(\.json))])
        for envelope in value["events"].array { try await consumeEvent(envelope) }
        for (runtime, raw) in value["cursors"].object {
            guard !raw["epoch"].string.isEmpty else { continue }
            let incoming = EventCursor(epoch: raw["epoch"].string, sequence: raw["sequence"].int)
            if let current = cursors[runtime], current.epoch == incoming.epoch, current.sequence > incoming.sequence { continue }
            if let current = cursors[runtime], current.epoch != incoming.epoch {
                guard current == before[runtime] else { continue }
                if selected?.runtimeID == runtime { liveTurns = [] }
            }
            cursors[runtime] = incoming
        }
        approvals = value["pendingRequests"].array.compactMap(PendingApproval.init)
        if let computer, let store { try await store.put(cursors, bucket: "cursors", key: computer.id) }
        if selected != nil, refreshHistory || !value["snapshotRequired"].array.isEmpty {
            invalidateHistory()
            do { try await loadHistory() }
            catch is CancellationError { throw CancellationError() }
            catch { /* loadHistory keeps the scoped error; a read failure does not close the event channel. */ }
        }
    }
    func receive(_ notification: JSON) async throws {
        switch notification["method"].string {
        case "codex/event": try await consumeEvent(notification["params"])
        case "assistant/stream": if assistant.stream(notification["params"]) { try await loadAssistant() }
        case "assistant/changed": try await loadAssistant()
        case "session/preferences/changed": publishSessionPreferencesChanged()
        case "pocket/resync": try await synchronize(refreshHistory: true)
        case "runtimes/changed":
            let before = runtimes.map { "\($0.id)|\($0.online)|\($0.agent)" }
            runtimes = notification["params"]["data"].array.map(Runtime.init); access = [:]
            // Which agents are running is read off the runtimes; a conversation merely loaded changes none of it.
            if before != runtimes.map({ "\($0.id)|\($0.online)|\($0.agent)" }) {
                Task { [weak self] in await self?.refreshAgents(); await self?.refreshCollab(); await self?.refreshTeams() }
            }
            try await loadChats()
        case Collab.changed:
            if let link = CollabLink(raw: notification["params"]["link"]) {
                let known = collab.contains { $0.id == link.id && $0.to.begun }
                collab = collab.holding(link)
                // A conversation begun on the computer (an agent gave the task itself) is one the list has yet to tell of.
                if !known && link.to.begun { try await loadChats() }
            }
        case Team.changed:
            teamRooms = teamRooms.holding(notification["params"]["room"])
            followTeam()
        case Team.templatesChanged:
            teamTemplates = TeamTemplate.list(notification["params"]["templates"])
        case "thread/access/changed": access = [:]; if selected != nil { try await refreshAccess() }
        case "devices/revoked": try await deviceRevoked(notification["params"]["deviceId"].string)
        default: break
        }
    }
    func consumeEvent(_ envelope: JSON) async throws {
        let runtime = envelope["runtimeId"].string
        let raw = envelope["cursor"].isNull ? envelope : envelope["cursor"]
        let incoming = EventCursor(epoch: raw["epoch"].string, sequence: raw["sequence"].int)
        guard !runtime.isEmpty, !incoming.epoch.isEmpty, incoming.sequence > 0 else { return }
        if let current = cursors[runtime] {
            if incoming.epoch == current.epoch && incoming.sequence <= current.sequence { return }
            if incoming.epoch != current.epoch || incoming.sequence != current.sequence + 1 {
                if !syncing { try await synchronize(refreshHistory: true) }; return
            }
        } else if incoming.sequence != 1, !syncing { try await synchronize(); return }
        cursors[runtime] = incoming
        let event = envelope["event"], params = event["params"]
        if let selected, selected.runtimeID == runtime, params["threadId"].string == selected.key.thread || params["thread"]["id"].string == selected.key.thread {
            if historyLoading {
                guard bufferedEvents.count < 512 else { throw PocketError.protocolFailure("history_backpressure") }
                bufferedEvents.append(envelope)
            }
            // A native snapshot may already include an event still queued on the transport.
            if timeline.cursor?.epoch != incoming.epoch || (timeline.cursor?.sequence ?? 0) < incoming.sequence {
                let turn = params["turnId"].optionalString ?? params["turn"]["id"].string
                if !turn.isEmpty { liveTurns.insert(turn) }
                timeline.apply(event)
                timeline.cursor = incoming
            }
            if ConversationTerminals.touches(event) { terminalsDirty = true }
            timeline = stoppedTimeline(timeline, chat: selected.key)
            if let store { try await store.put(timeline, bucket: "timeline", key: selected.id) }
            await observeFollows(selected.key, timeline: timeline)
            if event["method"].string == "thread/queue/changed" { try await loadQueue() }
            if event["method"].string == "thread/goal/updated" { goal = params["goal"].object.isEmpty ? nil : params["goal"] }
            if event["method"].string == "thread/goal/cleared" { goal = nil }
        }
        // Said after a change asked for from a phone, and whenever the agent changes its own mode (leaving a plan, say).
        // An agent lists what it takes after a slash once a session is open, and again whenever that changes.
        let eventMethod = event["method"].string, eventThread = params["threadId"].string
        if event["id"].isNull, !eventThread.isEmpty, eventMethod == CodingAgents.modeUpdated || eventMethod == Collab.agentCommandsUpdated,
           let chat = chats.first(where: { $0.key.thread == eventThread && $0.runtimeID == runtime })
               ?? (selected?.key.thread == eventThread && selected?.runtimeID == runtime ? selected : nil) {
            if eventMethod == CodingAgents.modeUpdated { agentModes = agentModes.holding(chat, AgentModes(raw: params["agentModes"])) }
            else { agentCommands = agentCommands.holding(chat, AgentCommand.list(params["agentCommands"])) }
        }
        // A member of the open conversation's team: what it does is kept beside the conversation it is a member of. What
        // it writes is taken whole when written, not letter by letter: its conversation is read again as each turn ends.
        let memberThread = eventThread.isEmpty ? params["thread"]["id"].string : eventThread
        if event["id"].isNull, !memberThread.isEmpty, !eventMethod.localizedCaseInsensitiveContains("delta"),
           let info = runtimes.first(where: { $0.id == runtime }), let computer = computer?.id {
            let key = ThreadKey(computer: computer, store: info.storeID, thread: memberThread)
            if var held = memberTimelines[key] {
                held.apply(event)
                if memberTimelines[key] != nil { memberTimelines[key] = held }
                if eventMethod == "turn/completed", let member = teamFor()?.members.first(where: { $0.begun && $0.key(computer) == key }) {
                    Task { [weak self] in await self?.readMember(key, member) }
                }
            }
        }
        // Several conversations can run at once: each directory row follows its own thread's status.
        let thread = ThreadStatus.thread(params)
        if !thread.isEmpty, let index = chats.firstIndex(where: { $0.key.thread == thread && $0.runtimeID == runtime }) {
            let current = chats[index].raw["status"]["type"].optionalString ?? chats[index].raw["status"].string
            if let status = ThreadStatus.after(method: event["method"].string, params: params, current: current), status != current {
                chats[index].raw["status"] = .string(status)
            }
        }
        if !event["id"].isNull, let approval = PendingApproval(wrapper: envelope), !approvals.contains(where: { $0.id == approval.id }) { approvals.append(approval) }
        if event["method"].string == "serverRequest/resolved" || event["method"].string == "request/resolved" { try await synchronize() }
        // The cursor is committed after its visible effects, never ahead of the cache.
        if let computer, let store { try await store.put(cursors, bucket: "cursors", key: computer.id) }
    }
    /// The launcher's long-press menu lists the conversations worked in last; a tap opens one the way a notification does.
    func publishConversationShortcuts() {
        guard !testFixture else { return }
        let picked = ConversationShortcuts.pick(chats: chats, computer: computer?.id ?? "")
        UIApplication.shared.shortcutItems = picked.enumerated().map { slot, item in
            UIApplicationShortcutItem(type: "dev.codexpocket.ios.chat", localizedTitle: item.label, localizedSubtitle: item.long,
                                      icon: UIApplicationShortcutIcon(systemImageName: "bubble.left"),
                                      userInfo: ["pocketChat": item.key as NSString, "slot": NSNumber(value: slot + 1)])
        }
    }
    func openShortcut(_ encoded: String) async {
        guard let key = ThreadKey(encoded: encoded) else { return }
        if let chat = chats.first(where: { $0.key == key }) { try? await open(chat); tab = 0; return }
        if online { try? await loadChats() }
        if let chat = chats.first(where: { $0.key == key }) { try? await open(chat); tab = 0 }
        else { error = "这段对话已不在电脑上，快捷方式已更新。" }
        publishConversationShortcuts()
    }
    func consumeIntentDestination() {
        let defaults = UserDefaults(suiteName: AppStorageLocation.group)
        guard let value = defaults?.string(forKey: "intent-destination") else { return }
        defaults?.removeObject(forKey: "intent-destination")
        if value == "capture" { tab = 1; openCapture = true } else if value == "assistant" { tab = 2 }
    }
}
