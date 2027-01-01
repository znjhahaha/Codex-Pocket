import Foundation

public struct ThreadKey: Codable, Hashable, Sendable {
    public var computer: String
    public var store: String
    public var thread: String
    public init(computer: String, store: String, thread: String) { self.computer = computer; self.store = store; self.thread = thread }
    public var encoded: String { (try? JSON.array([.string(computer), .string(store), .string(thread)]).encoded()) ?? "" }
    /// Reads the form `encoded` writes, as a launcher shortcut or a notification carries it.
    public init?(encoded: String) {
        guard let value = try? JSON(text: encoded) else { return nil }
        let parts = value.array
        guard parts.count == 3, !parts[0].string.isEmpty, !parts[1].string.isEmpty, !parts[2].string.isEmpty else { return nil }
        computer = parts[0].string; store = parts[1].string; thread = parts[2].string
    }
    public var selector: JSON { ["computerId": .string(computer), "configStoreId": .string(store), "threadId": .string(thread)] }
}

public struct Runtime: Codable, Hashable, Identifiable, Sendable {
    public let raw: JSON
    public init(_ raw: JSON) { self.raw = raw }
    public var id: String { raw["id"].string }
    public var storeID: String { raw["configStoreId"].string }
    public var source: String { raw["source"].string }
    public var online: Bool { raw["online"].bool }
    public var role: String { raw["role"]["kind"].string }
    public var label: String { source == "desktop" ? "跟随桌面" : "独立 CLI" }
    public func supports(_ method: String) -> Bool { raw["capabilities"].array.contains(.string(method)) }
    public func field(_ field: String, method: String) -> Bool { raw["capabilityFields"][method].array.contains(.string(field)) }
}

public struct Chat: Codable, Hashable, Identifiable, Sendable {
    public var key: ThreadKey
    public var runtimeID: String
    public var raw: JSON
    public var id: String { key.encoded }
    public var title: String { raw["name"].optionalString ?? "新对话" }
    public var preview: String { raw["preview"].string }
    public var cwd: String { raw["cwd"].string }
    public var project: String { raw["projectId"].optionalString ?? cwd }
    public var parent: String? { raw["parentThreadId"].optionalString }
    public var subagent: Bool { raw["isSubagent"].bool || parent != nil }
    /// The agent that owns the conversation; conversations from before agents were named are Codex's.
    public var agent: String {
        let value = raw["agent"].string.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? CodingAgents.codex : value
    }
    public var isCodex: Bool { agent == CodingAgents.codex }
    public var archived: Bool { raw["archived"].bool }
    public var conflict: Bool { raw["conflict"].bool }
    /// A live conversation can display pictures served by its store's history reader.
    public func mediaOwner(_ block: JSON) throws -> JSON {
        let runtime = block["runtimeId"].optionalString ?? runtimeID
        guard runtime == runtimeID || runtime == "history:\(key.store)",
              block["threadId"].isNull || block["threadId"].string == key.thread,
              !block["turnId"].string.isEmpty, !block["itemId"].string.isEmpty,
              !block["mediaId"].string.isEmpty else { throw PocketError.protocolFailure("media_scope") }
        return ["runtimeId": .string(runtime), "threadId": .string(key.thread), "turnId": block["turnId"],
                "itemId": block["itemId"], "mediaId": block["mediaId"]]
    }
    public init(key: ThreadKey, runtimeID: String, raw: JSON) { self.key = key; self.runtimeID = runtimeID; self.raw = raw }
    public init?(computer: String, raw: JSON, runtimes: [Runtime]) {
        let runtime = runtimes.first { $0.id == raw["runtimeId"].string }
        let store = raw["configStoreId"].optionalString ?? runtime?.storeID ?? ""
        guard !store.isEmpty, !raw["id"].string.isEmpty else { return nil }
        key = ThreadKey(computer: computer, store: store, thread: raw["id"].string)
        runtimeID = raw["runtimeId"].optionalString ?? "history:\(store)"; self.raw = raw
    }
}

/// GPT-6.3 offers a Persistent effort the provider lists beside the ordinary levels.
public let persistentEffort = "persistent"

/// Match the provider's wire slug, never a display name or an arbitrary substring (6.30, 16.3).
public func isGpt63(_ model: String) -> Bool {
    let slug = (model.components(separatedBy: "/").last ?? model).lowercased()
    return slug == "gpt-6.3" || slug.hasPrefix("gpt-6.3-")
}

public struct NativeModel: Codable, Hashable, Identifiable, Sendable {
    public let raw: JSON
    public init(_ raw: JSON) { self.raw = raw }
    public var id: String { raw["model"].optionalString ?? raw["id"].string }
    public var name: String { raw["displayName"].optionalString ?? id }
    public var efforts: [String] { raw["supportedReasoningEfforts"].array.compactMap { $0["reasoningEffort"].optionalString } }
    public var defaultEffort: String { raw["defaultReasoningEffort"].string }
    public var fast: Bool { (raw["serviceTiers"].array + raw["additionalSpeedTiers"].array).contains { $0.string == "fast" || $0["id"].string == "fast" || $0["serviceTier"].string == "fast" || $0["speedTier"].string == "fast" } }
    /// Persistent is offered only by GPT-6.3, however the catalog lists it.
    public func supportsEffort(_ value: String) -> Bool { efforts.contains(value) && (value != persistentEffort || isGpt63(id)) }
}

public struct PendingApproval: Codable, Identifiable, Hashable, Sendable {
    public var runtimeID: String
    public var requestID: JSON
    public var method: String
    public var params: JSON
    public var deliveryPending: Bool
    public var id: String { runtimeID + ":" + ((try? requestID.encoded()) ?? "") }
    public var threadID: String { params["threadId"].string }
    public init?(wrapper: JSON) {
        let event = wrapper["event"]
        guard !event["id"].isNull else { return nil }
        runtimeID = wrapper["runtimeId"].string; requestID = event["id"]
        method = event["method"].string; params = event["params"]; deliveryPending = wrapper["deliveryPending"].bool
    }
}

public struct SendSettings: Codable, Equatable, Sendable {
    public var model: String?
    public var effort: String?
    public var plan: Bool
    public var fast: Bool
    public var modeKnown = false
    public var serviceTierKnown = false
    public var effortKnown = false
    public init(model: String? = nil, effort: String? = nil, plan: Bool = false, fast: Bool = false) {
        self.model = model; self.effort = effort; self.plan = plan; self.fast = fast
    }
    public var fields: [String: JSON] {
        var fields: [String: JSON] = [:]
        if let model { fields["model"] = .string(model) }
        if effort != nil || effortKnown { fields["effort"] = effort.map(JSON.string) ?? .null }
        if fast || serviceTierKnown { fields["serviceTier"] = fast ? "fast" : .null }
        if plan || modeKnown, let model {
            fields["collaborationMode"] = ["mode": plan ? "plan" : "default", "settings": ["model": .string(model), "reasoning_effort": effort.map(JSON.string) ?? .null, "developer_instructions": .null]]
        }
        return fields
    }
    public static func parse(_ raw: JSON) -> SendSettings {
        let collaboration = raw["collaborationMode"], nested = collaboration["settings"]
        var value = SendSettings(model: nested["model"].optionalString ?? raw["model"].optionalString,
                                 effort: nested["reasoning_effort"].optionalString ?? raw["effort"].optionalString ?? raw["reasoningEffort"].optionalString,
                                 plan: collaboration["mode"].string == "plan", fast: raw["serviceTier"].string == "fast")
        value.modeKnown = raw.object.keys.contains("collaborationMode")
        value.serviceTierKnown = raw.object.keys.contains("serviceTier")
        value.effortKnown = raw.object.keys.contains("effort") || raw.object.keys.contains("reasoningEffort") || nested.object.keys.contains("reasoning_effort")
        return value
    }
}

public struct WireAction: Sendable {
    public var method: String
    public var params: JSON
    public init(_ method: String, _ params: JSON = [:]) { self.method = method; self.params = params }
}

public enum Payloads {
    public static func native(runtime: String, method: String, params: JSON) -> WireAction {
        WireAction("codex/request", ["runtimeId": .string(runtime), "method": .string(method), "params": params])
    }
    public static func send(chat: Chat, text: String, input: [JSON], activeTurn: String?, steer: Bool, settings: SendSettings, clientID: String) throws -> WireAction {
        guard !steer || activeTurn != nil else { throw PocketError.unavailable("这轮已结束，请发送新消息。") }
        var content = input
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { content.insert(["type": "text", "text": .string(text)], at: 0) }
        guard !content.isEmpty else { throw PocketError.unavailable("请先写点内容。") }
        let method = steer ? "turn/steer" : activeTurn == nil ? "turn/start" : "thread/queue/add"
        var params: JSON = ["threadId": .string(chat.key.thread), "input": .array(content), "clientUserMessageId": .string(clientID)]
        if steer { params["expectedTurnId"] = .string(activeTurn!) }
        else if activeTurn == nil { params = params.merging(settings.fields) }
        return native(runtime: chat.runtimeID, method: method, params: params)
    }
    public static func approval(_ approval: PendingApproval, response: JSON) -> WireAction {
        WireAction("approvals/respond", ["runtimeId": .string(approval.runtimeID), "requestId": approval.requestID, "response": response])
    }
    public static func assistant(_ method: String, runtime: String, fields: [String: JSON] = [:]) -> WireAction {
        WireAction(method, .object(fields.merging(["runtimeId": .string(runtime)]) { _, v in v }))
    }
}

public struct MediaAccumulator: Sendable {
    public let id: String
    public let maxBytes: Int
    public private(set) var data = Data()
    public private(set) var complete = false
    private var size: Int64?
    public init(id: String, maxBytes: Int = 24 * 1024 * 1024) { self.id = id; self.maxBytes = maxBytes }
    public mutating func append(_ chunk: JSON) throws {
        guard !complete, chunk["mediaId"].string == id, chunk["offset"].int == data.count,
              chunk["size"].int > 0, chunk["size"].int <= maxBytes,
              size == nil || size == chunk["size"].int,
              let bytes = Data(base64Encoded: chunk["data"].string), !bytes.isEmpty,
              data.count + bytes.count <= chunk["size"].int else { throw PocketError.protocolFailure("media_chunk") }
        if chunk["eof"].bool && data.count + bytes.count != chunk["size"].int { throw PocketError.protocolFailure("media_truncated") }
        size = chunk["size"].int; data.append(bytes); complete = chunk["eof"].bool
    }
}
