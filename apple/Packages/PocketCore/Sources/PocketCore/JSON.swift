import Foundation

/// Lossless protocol values. Unknown broker fields survive caching and forwarding.
public enum JSON: Codable, Hashable, Sendable {
    case null, bool(Bool), integer(Int64), unsigned(UInt64), number(Double), string(String), array([JSON]), object([String: JSON])

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let v = try? value.decode(Bool.self) { self = .bool(v) }
        else if let v = try? value.decode(Int64.self) { self = .integer(v) }
        else if let v = try? value.decode(UInt64.self) { self = .unsigned(v) }
        else if let v = try? value.decode(Double.self) { self = .number(v) }
        else if let v = try? value.decode(String.self) { self = .string(v) }
        else if let v = try? value.decode([JSON].self) { self = .array(v) }
        else { self = .object(try value.decode([String: JSON].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .integer(let v): try c.encode(v)
        case .unsigned(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }
    public init(data: Data) throws { self = try JSONDecoder().decode(JSON.self, from: data) }
    public init(text: String) throws { try self.init(data: Data(text.utf8)) }
    public func encoded() throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }
    public subscript(_ key: String) -> JSON {
        get { object[key] ?? .null }
        set { var values = object; values[key] = newValue; self = .object(values) }
    }
    public var object: [String: JSON] { if case .object(let value) = self { return value }; return [:] }
    public var array: [JSON] { if case .array(let value) = self { return value }; return [] }
    public var string: String { if case .string(let value) = self { return value }; return "" }
    public var optionalString: String? { string.isEmpty ? nil : string }
    public var bool: Bool { if case .bool(let value) = self { return value }; return false }
    public var int: Int64 { if case .integer(let value) = self { return value }; return 0 }
    public var isNull: Bool { self == .null }
    public func merging(_ fields: [String: JSON]) -> JSON { .object(object.merging(fields) { _, new in new }) }
}
extension JSON: ExpressibleByStringLiteral { public init(stringLiteral value: String) { self = .string(value) } }
extension JSON: ExpressibleByIntegerLiteral { public init(integerLiteral value: Int64) { self = .integer(value) } }
extension JSON: ExpressibleByBooleanLiteral { public init(booleanLiteral value: Bool) { self = .bool(value) } }
extension JSON: ExpressibleByArrayLiteral { public init(arrayLiteral elements: JSON...) { self = .array(elements) } }
extension JSON: ExpressibleByDictionaryLiteral { public init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(uniqueKeysWithValues: elements)) } }

public enum PocketError: Error, LocalizedError, Equatable, Sendable {
    case invalidPairing, unavailable(String), protocolFailure(String), uncertain(String), storage(String), staleConnection
    public var errorDescription: String? {
        switch self {
        case .invalidPairing: return "配对码无效或已过期，请在电脑上重新生成。"
        case .unavailable(let text): return text
        case .protocolFailure: return "电脑返回的数据无法使用，请更新电脑助手后重试。"
        case .uncertain: return "发送结果尚未确认，消息已保留，不会重复发送。"
        case .storage: return "无法保存资料，请检查手机剩余空间。"
        case .staleConnection: return "连接已切换，请重新打开。"
        }
    }
}

public protocol PocketTransport: Sendable {
    func connect(config: JSON) async throws
    func request(method: String, params: JSON, commandID: String?, timeout: UInt32) async throws -> JSON
    func nextEvent() async throws -> JSON?
    func disconnect() async
}
