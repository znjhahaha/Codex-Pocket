import Foundation

public struct AssistantContext: Equatable, Sendable {
    public let computer: String
    public let identity: String
    public let runtime: String
    public let conversation: String
    public let generation: UInt64
    public init(computer: String, state: AssistantState, generation: UInt64) {
        self.computer = computer; identity = state.identity; runtime = state.runtime; conversation = state.conversation; self.generation = generation
    }
    public func matches(computer: String?, state: AssistantState, generation: UInt64) -> Bool {
        computer == self.computer && state.identity == identity && state.runtime == runtime && state.conversation == conversation && generation == self.generation
    }
    public var preparation: WireAction {
        WireAction("assistant/prepare", identity.isEmpty ? [:] : ["scopeId": .string(identity)])
    }
}

public struct AssistantProjectProof: Equatable, Sendable {
    public let chat: Chat
    public let context: AssistantContext
    public let sourceGeneration: String
    public let permissionRevision: String
    public let writable: Bool
    public init(chat: Chat, context: AssistantContext, reply: JSON) throws {
        let keys: Set<String> = ["sourceRuntimeId", "sourceConfigStoreId", "threadId", "verified", "writable", "sourceGeneration", "permissionRevision"]
        let textKeys = ["sourceRuntimeId", "sourceConfigStoreId", "threadId", "sourceGeneration", "permissionRevision"]
        guard Set(reply.object.keys) == keys, reply["sourceRuntimeId"].string == chat.runtimeID,
              reply["sourceConfigStoreId"].string == chat.key.store, reply["threadId"].string == chat.key.thread,
              reply["verified"] == true, case .bool(let writable) = reply["writable"],
              textKeys.allSatisfy({ key in
                  guard let value = reply[key].optionalString else { return false }
                  return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= 256 && !value.contains("\0")
              }),
              !chat.subagent, !chat.conflict, chat.key.computer == context.computer else { throw PocketError.protocolFailure("assistant_project_proof") }
        self.chat = chat; self.context = context; self.writable = writable
        sourceGeneration = reply["sourceGeneration"].string; permissionRevision = reply["permissionRevision"].string
    }
}

public struct AssistantScheduleDraft: Equatable, Sendable {
    public var prompt: String
    public var kind: String
    public var date: Date
    public var zone: String
    public var interval: Int
    public var weekday: Int
    public var writes: Bool
    public var missedPolicy: String
    public init(existing: JSON? = nil, now: Date = Date(), zone defaultZone: String = TimeZone.current.identifier) {
        let spec = existing?["spec"] ?? [:]
        prompt = spec["prompt"].string; kind = spec["kind"].object.keys.sorted().first ?? "Once"
        zone = spec["zone"]["name"].optionalString ?? defaultZone
        let values = spec["kind"][kind]
        interval = values["every_ms"].int > 0 ? max(1, Int(values["every_ms"].int / 60_000)) : 60
        weekday = Int(values["weekday"].int)
        writes = spec["writes"].bool; missedPolicy = existing?["missed_policy"].optionalString ?? "skip"
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: zone) ?? .current
        if kind == "Once", case .integer(let at) = values["at_ms"], at >= 0 { date = Date(timeIntervalSince1970: Double(at) / 1000) }
        else if kind == "Daily" || kind == "Weekly" {
            date = calendar.date(bySettingHour: Int(values["hour"].int), minute: Int(values["minute"].int), second: 0, of: now) ?? now
        } else { date = now.addingTimeInterval(3600) }
    }
    public func action(runtime: String, existing: JSON? = nil, project: Chat? = nil, proof: AssistantProjectProof? = nil,
                       context: AssistantContext, now: Date = Date()) throws -> WireAction {
        guard ["skip", "run_once"].contains(missedPolicy), (0...6).contains(weekday), !runtime.isEmpty, runtime == context.runtime else { throw PocketError.protocolFailure("schedule_choice") }
        var spec: JSON
        if let existing, retainsOneShot(existing) {
            try AssistantSchedule.validatePrompt(prompt)
            guard TimeZone(identifier: zone) != nil else { throw PocketError.unavailable("请选择有效时区。") }
            // Reuse the exact integer and its original coverage. Converting through Date can lose
            // milliseconds; replacing an expired instant with now would run the task again.
            spec = ["prompt": .string(prompt), "writes": false, "kind": existing["spec"]["kind"], "zone": existing["spec"]["zone"]]
        } else {
            spec = try AssistantSchedule.spec(prompt: prompt, kind: kind, date: date, zone: zone, interval: interval, now: now)
        }
        if kind == "Weekly" { spec["kind"]["Weekly"]["weekday"] = .integer(Int64(weekday)) }
        var fields: [String: JSON] = ["spec": spec]
        if let existing {
            guard !existing["id"].string.isEmpty, case .bool(let originalWrites) = existing["spec"]["writes"] else { throw PocketError.protocolFailure("schedule_identity") }
            spec["writes"] = .bool(originalWrites)
            // Editing the prompt must not reset an interval's established cadence.
            if kind == "Interval", existing["spec"]["kind"]["Interval"]["every_ms"].int > 0,
               interval == AssistantScheduleDraft(existing: existing, now: now).interval {
                spec["kind"] = existing["spec"]["kind"]
            }
            fields = ["scheduleId": existing["id"], "missedPolicy": .string(missedPolicy), "spec": spec]
        } else if let project {
            guard project.key.computer == context.computer, !project.subagent, !project.conflict else { throw PocketError.staleConnection }
            if writes {
                guard let proof, proof.context == context, proof.chat.key == project.key, proof.chat.runtimeID == project.runtimeID, proof.writable else {
                    throw PocketError.unavailable("所选项目尚未确认已有写入权限。")
                }
            }
            spec["writes"] = .bool(writes)
            fields = ["threadId": .string(project.key.thread), "sourceRuntimeId": .string(project.runtimeID), "sourceConfigStoreId": .string(project.key.store), "spec": spec]
        } else {
            // The broker grants writes within its own assistant workspace independently of this flag.
            spec["writes"] = false; fields["spec"] = spec
        }
        return Payloads.assistant(existing == nil ? "assistant/schedule/create" : "assistant/schedule/update", runtime: runtime, fields: fields)
    }
    public func retainsOneShot(_ existing: JSON) -> Bool {
        guard kind == "Once", case .integer(let at) = existing["spec"]["kind"]["Once"]["at_ms"], at >= 0,
              zone == existing["spec"]["zone"]["name"].string else { return false }
        return date == Date(timeIntervalSince1970: Double(at) / 1000)
    }
}

public enum AssistantFolder {
    public static func action(_ folder: String, context: AssistantContext) throws -> WireAction {
        try validate(folder)
        return WireAction("assistant/prepare", context.preparation.params.merging(["folder": .string(folder)]))
    }
    public static func validate(_ folder: String) throws {
        let windows = folder.range(of: "^[A-Za-z]:[/\\\\]", options: .regularExpression) != nil
        let components = (windows ? folder.replacingOccurrences(of: "\\", with: "/") : folder).split(separator: "/")
        guard !folder.isEmpty, folder.utf8.count <= 4096, folder.rangeOfCharacter(from: .controlCharacters) == nil,
              !folder.hasPrefix("//"), !folder.hasPrefix("\\\\"), windows || folder.hasPrefix("/"),
              !components.contains("..") else { throw PocketError.unavailable("请输入电脑上的完整本地目录，不支持相对路径或网络共享。") }
    }
    public static func verified(_ snapshot: JSON, requested: String, context: AssistantContext) throws -> String {
        var state = AssistantState(); state.read(snapshot)
        guard snapshot["fresh"] == true, state.identity == context.identity,
              let actual = snapshot["defaultFolder"].optionalString,
              ProjectCreation.pathKey(actual) == ProjectCreation.pathKey(requested) else {
            throw PocketError.unavailable("尚未读回所选的默认目录，请读取保存结果；不会再次提交。")
        }
        try validate(actual)
        return actual
    }
    @MainActor public static func save(_ folder: String, context: AssistantContext,
                                       write: (WireAction) async throws -> Void, read: () async throws -> JSON) async throws -> String {
        try await write(action(folder, context: context))
        return try verified(await read(), requested: folder, context: context)
    }
}

public enum AssistantModels {
    public static func catalog(_ raw: JSON) -> [JSON] {
        var seen: Set<String> = []
        return raw.array.filter { $0["hidden"] != true && $0["visibility"].string != "hide" && !name($0).isEmpty && seen.insert(name($0)).inserted }
    }
    public static func name(_ model: JSON) -> String {
        guard let value = model["model"].optionalString ?? model["slug"].optionalString,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.utf8.count <= 256,
              value.rangeOfCharacter(from: .controlCharacters) == nil else { return "" }
        return value
    }
    public static func effective(settings: JSON, models: [JSON], coordinator: Bool) -> JSON? {
        let requested = coordinator ? settings["coordinator_model"].optionalString ?? settings["model"].optionalString : settings["model"].optionalString
        return models.first { item in
            if let requested { return name(item) == requested || item["id"].string == requested }
            return item["isDefault"] == true
        }
    }
    public static func efforts(_ model: JSON) -> [String] {
        let fields = ["supportedReasoningEfforts", "supported_reasoning_efforts", "supported_reasoning_levels", "reasoning_efforts"]
        let values = fields.first { if case .array = model[$0] { return true }; return false }.map { model[$0].array } ?? []
        var seen: Set<String> = []
        return values.compactMap { $0.optionalString ?? $0["reasoningEffort"].optionalString ?? $0["reasoning_effort"].optionalString ?? $0["effort"].optionalString }
            .filter { !$0.isEmpty && $0.trimmingCharacters(in: .whitespacesAndNewlines) == $0 && $0.utf8.count <= 64 && $0.rangeOfCharacter(from: .controlCharacters) == nil && seen.insert($0).inserted }
    }
    /// The levels the model menu offers: the ordinary track, then Persistent for GPT-6.3 when the provider lists it.
    public static func effortChoices(_ model: JSON) -> [String] {
        let ordinary = ["low", "medium", "high", "xhigh", "max"].filter(efforts(model).contains)
        return supportsEffort(model, persistentEffort) ? ordinary + [persistentEffort] : ordinary
    }
    public static func supportsEffort(_ model: JSON, _ value: String) -> Bool {
        efforts(model).contains(value) && (value != persistentEffort || isGpt63(name(model)))
    }
    public static func patch(settings: JSON, models: [JSON], coordinator: Bool, model: String? = nil, effort: String? = nil, selectingEffort: Bool) throws -> JSON {
        let modelKey = coordinator ? "coordinator_model" : "model", effortKey = coordinator ? "coordinator_effort" : "effort"
        if selectingEffort {
            if let effort {
                guard let chosen = effective(settings: settings, models: models, coordinator: coordinator), supportsEffort(chosen, effort) else { throw PocketError.unavailable("当前模型未提供这项思考强度。") }
            }
            let patch: JSON = .object([effortKey: effort.map(JSON.string) ?? .null])
            try validateChanged(settings: settings, patch: patch, models: models)
            return patch
        }
        if let model { guard models.contains(where: { name($0) == model }) else { throw PocketError.unavailable("当前电脑尚未提供这个模型。") } }
        var patch: JSON = .object([modelKey: model.map(JSON.string) ?? .null])
        var next = settings; next[modelKey] = patch[modelKey]
        if let explicit = settings[effortKey].optionalString,
           let chosen = effective(settings: next, models: models, coordinator: coordinator), !supportsEffort(chosen, explicit) { patch[effortKey] = .null }
        try validateChanged(settings: settings, patch: patch, models: models)
        return patch
    }
    private static func validateChanged(settings: JSON, patch: JSON, models: [JSON]) throws {
        let next = settings.merging(patch.object)
        for coordinator in [false, true] {
            let beforeModel = effective(settings: settings, models: models, coordinator: coordinator)
            let nextModel = effective(settings: next, models: models, coordinator: coordinator)
            let priorEffort = coordinator ? settings["coordinator_effort"].optionalString ?? settings["effort"].optionalString : settings["effort"].optionalString
            let nextEffort = coordinator ? next["coordinator_effort"].optionalString ?? next["effort"].optionalString : next["effort"].optionalString
            if nextModel != beforeModel || nextEffort != priorEffort, let nextEffort {
                guard let nextModel, supportsEffort(nextModel, nextEffort) else { throw PocketError.unavailable(coordinator ? "助理模型不支持继承的思考强度，请先选择它支持的强度。" : "任务模型未提供这项思考强度。") }
            }
        }
    }
}

public enum AssistantTaskActions {
    public static func conversation(_ task: JSON, fallback: String) -> String { task["conversationId"].optionalString ?? task["conversation_id"].optionalString ?? fallback }
    public static func scope(task: JSON, context: AssistantContext, fallbackConversation: String) -> String {
        (try? JSON.array(["assistant-task", .string(context.computer), .string(context.identity), .string(conversation(task, fallback: fallbackConversation)), task["id"]]).encoded()) ?? ""
    }
    public static func followup(task: JSON, context: AssistantContext, fallbackConversation: String, text: String) throws -> WireAction {
        let conversation = conversation(task, fallback: fallbackConversation)
        guard !task["id"].string.isEmpty, !conversation.isEmpty, !context.identity.isEmpty, !context.runtime.isEmpty, task["reconciliation_required"] == false,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 65_536, !text.contains("\0") else { throw PocketError.unavailable("请先确认任务状态，再填写补充要求。") }
        return Payloads.assistant("assistant/send", runtime: context.runtime, fields: ["scopeId": .string(context.identity), "conversationId": .string(conversation), "taskId": task["id"], "message": .string(text)])
    }
    public static func memoryEnabled(taskID: String, snapshot: JSON) -> Bool {
        memoryBlocker(taskID: taskID, snapshot: snapshot) == nil
    }
    public static func usedMemories(taskID: String, snapshot: JSON) -> [String] {
        var seen: Set<String> = []
        // The service records usage against each execution operation, not the task itself.
        return snapshot["operations"].array.filter {
            ($0["task_id"].optionalString ?? $0["taskId"].optionalString) == taskID
        }.flatMap { snapshot["memoryUsage"][$0["id"].string].array.compactMap(\.optionalString) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
    public static func draftAfterTransfer(_ snapshot: DraftSnapshot, scope: String, receiptFloor: UInt64, entries: [OutboxEntry]) -> DraftSnapshot {
        let transferred = entries.filter { $0.scope == scope && $0.method == "assistant/send" && $0.state != .cancelled }
            .compactMap(\.draftRevision).map { $0 &+ 1 }.max() ?? 0
        let floor = max(receiptFloor, transferred)
        return snapshot.revision < floor ? DraftSnapshot(revision: floor) : snapshot
    }
    public static func memoryBlocker(taskID: String, snapshot: JSON) -> String? {
        var current: String? = taskID, visited: Set<String> = []
        while let id = current, visited.insert(id).inserted {
            if snapshot["memoryDisabledTasks"].array.contains(.string(id)) { return id }
            let task = snapshot["tasks"].array.first { $0["id"].string == id }
            let own = task?["assignment"] ?? .null
            let assignment = own.isNull ? snapshot["assignments"].array.first { $0["task_id"].string == id } ?? .null : own
            current = assignment["continue_from_task"].optionalString
        }
        return nil
    }
}
