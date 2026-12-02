import Foundation

struct ReferenceArchive: Codable {
    var version = 1
    var spans: [ReferenceSpan]
}

/// The durable identity of the workspace in which a person selected a catalog row.
public struct ReferenceScope: Codable, Hashable, Sendable {
    public var key: ThreadKey
    public var runtime: String
    public var cwd: String
    public init(key: ThreadKey, runtime: String, cwd: String) { self.key = key; self.runtime = runtime; self.cwd = cwd }
    public init(chat: Chat) { self.init(key: chat.key, runtime: chat.runtimeID, cwd: chat.cwd) }
    // The broker compares wire strings exactly, including distinct Unicode paths.
    private var identityBytes: [Data] { [key.computer, key.store, key.thread, runtime, cwd].map { Data($0.utf8) } }
    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.identityBytes == rhs.identityBytes }
    public func hash(into hasher: inout Hasher) { hasher.combine(identityBytes) }
}

public struct CatalogReference: Codable, Hashable, Identifiable, Sendable {
    public let raw: JSON
    public init?(_ raw: JSON) {
        guard ["file", "skill", "mention"].contains(raw["type"].string),
              Self.label(raw["name"].string), Self.label(raw["path"].string),
              ["supported", "enabled", "installed"].allSatisfy({ raw.object[$0] == nil || raw[$0] == true }) else { return nil }
        let display = raw["displayName"].optionalString ?? raw["name"].string
        guard Self.label(display) else { return nil }
        self.raw = raw
        guard raw.object["token"] == nil || raw["token"].string == token else { return nil }
    }
    private static func label(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.rangeOfCharacter(from: .controlCharacters) == nil
    }
    public var type: String { raw["type"].string }
    public var name: String { raw["name"].string }
    public var path: String { raw["path"].string }
    public var displayName: String { raw["displayName"].optionalString ?? name }
    public var detail: String { raw["description"].optionalString ?? path }
    public var identity: JSON { ["type": .string(type), "name": .string(name), "path": .string(path)] }
    public var id: String { (try? identity.encoded()) ?? "" }
    public var wireID: Data { Data(id.utf8) }
    public var token: String { type == "file" ? "@" + path : (type == "skill" ? "$" : "@") + name }
    public var native: JSON? { type == "file" ? nil : identity }
}

public struct ReferenceCatalog: Equatable, Sendable {
    public let entries: [CatalogReference]
    public let truncated: Bool
    public let unsupported: Set<String>
    public init(_ raw: JSON) throws {
        guard case .array = raw["data"] else { throw PocketError.protocolFailure("reference_catalog") }
        var seen: Set<Data> = []
        entries = raw["data"].array.compactMap(CatalogReference.init).filter { seen.insert($0.wireID).inserted }
        truncated = raw["truncated"].bool
        unsupported = Set(raw["unsupported"].array.compactMap(\.optionalString))
    }
    /// The broker limit is bytes, not Characters or UTF-16 code units.
    public static func query(_ value: String) -> String {
        var result = ""
        for character in value {
            let next = String(character)
            guard result.utf8.count + next.utf8.count <= 256 else { break }
            result += next
        }
        return result
    }
    public func contains(_ reference: CatalogReference) -> Bool { entries.contains { $0.wireID == reference.wireID } }
}

public struct ReferenceSpan: Codable, Equatable, Sendable {
    public var start: Int
    public var end: Int
    public let reference: CatalogReference
    public let scope: ReferenceScope
    public let catalogPath: String?
    public init(start: Int, end: Int, reference: CatalogReference, scope: ReferenceScope, catalogPath: String? = nil) {
        self.start = start; self.end = end; self.reference = reference; self.scope = scope; self.catalogPath = catalogPath
    }
    public var range: NSRange { NSRange(location: start, length: end - start) }
}

/// A replacement reported by the editor in the BEFORE text's UTF-16 coordinates.
public struct ReferenceTextEdit: Equatable, Sendable {
    public let start: Int
    public let end: Int
    public let inserted: String
    public init(start: Int, end: Int, inserted: String) { self.start = start; self.end = end; self.inserted = inserted }
}
public struct PreparedReferences: Equatable, Sendable {
    public let text: String
    public let native: [JSON]
}
public struct ReferenceDraft: Equatable, Sendable {
    public let text: String
    public let spans: [ReferenceSpan]
    public init(text: String = "", spans: [ReferenceSpan] = []) {
        self.text = text
        let source = text as NSString
        let valid = spans.filter {
            $0.start >= 0 && $0.end > $0.start && $0.end <= source.length &&
            CatalogReference($0.reference.raw) != nil &&
            source.substring(with: $0.range).utf16.elementsEqual($0.reference.displayName.utf16)
        }.sorted { $0.start < $1.start }
        self.spans = valid.filter { span in valid.filter { $0.start < span.end && $0.end > span.start }.count == 1 }
    }
    public func inserting(_ reference: CatalogReference, scope: ReferenceScope, catalogPath: String? = nil) throws -> ReferenceDraft {
        guard spans.count < 12 else { throw PocketError.unavailable("一条消息最多引用 12 项。") }
        let prefix = text + (text.last.map { !$0.isWhitespace } == true ? " " : "")
        let start = prefix.utf16.count
        return ReferenceDraft(text: prefix + reference.displayName + " ", spans: spans + [
            ReferenceSpan(start: start, end: start + reference.displayName.utf16.count, reference: reference, scope: scope, catalogPath: catalogPath)
        ])
    }
    public func editing(_ after: String, edit: ReferenceTextEdit?) -> ReferenceDraft {
        let before = text as NSString, next = after as NSString
        if let edit {
            guard edit.start >= 0, edit.end >= edit.start, edit.end <= before.length,
                  before.replacingCharacters(in: NSRange(location: edit.start, length: edit.end - edit.start), with: edit.inserted).utf16.elementsEqual(after.utf16) else {
                return ReferenceDraft(text: after)
            }
            if edit.start == edit.end, edit.inserted.isEmpty { return self }
            return rebasing(after, spans: spans, start: edit.start, end: edit.end)
        }
        if text.utf16.elementsEqual(after.utf16) { return self }
        // Programmatic edits (for example appending a Stash marker) have no native range.
        // Revoke every span that any equally minimal repeated-text edit could touch.
        var start = 0, oldEnd = before.length, newEnd = next.length
        while start < min(oldEnd, newEnd), before.character(at: start) == next.character(at: start) { start += 1 }
        while oldEnd > start, newEnd > start, before.character(at: oldEnd - 1) == next.character(at: newEnd - 1) { oldEnd -= 1; newEnd -= 1 }
        var suffix = 0
        while suffix < min(before.length, next.length), before.character(at: before.length - 1 - suffix) == next.character(at: next.length - 1 - suffix) { suffix += 1 }
        let earliest = min(before.length, next.length) - suffix, removed = max(0, before.length - next.length)
        let safe = earliest < start ? spans.filter { $0.end <= earliest || $0.start >= start + removed } : spans
        return rebasing(after, spans: safe, start: start, end: oldEnd)
    }
    private func rebasing(_ after: String, spans: [ReferenceSpan], start: Int, end: Int) -> ReferenceDraft {
        let delta = after.utf16.count - text.utf16.count
        return ReferenceDraft(text: after, spans: spans.compactMap { span in
            if span.end <= start { return span }
            if span.start >= end { var moved = span; moved.start += delta; moved.end += delta; return moved }
            return nil
        })
    }
    public var prepared: PreparedReferences {
        let wire = NSMutableString(string: text)
        for span in spans.reversed() { wire.replaceCharacters(in: span.range, with: span.reference.token) }
        var seen: Set<Data> = []
        let native = spans.compactMap { span -> JSON? in
            guard let input = span.reference.native, seen.insert(span.reference.wireID).inserted else { return nil }
            return input
        }
        return PreparedReferences(text: wire as String, native: native)
    }
    public func revalidated(scope: ReferenceScope, read: (String?, String) async throws -> ReferenceCatalog) async throws -> PreparedReferences {
        guard spans.allSatisfy({ $0.scope == scope }) else { throw PocketError.unavailable("会话的工作区已改变，请重新选择引用。") }
        // Native references must appear in the same unfiltered catalog used by broker validation.
        // A query cannot authorize an entry the broker's current root catalog would reject.
        if spans.contains(where: { $0.reference.native != nil }) {
            let catalog = try await read(nil, "")
            guard spans.filter({ $0.reference.native != nil }).allSatisfy({ catalog.contains($0.reference) }) else {
                throw PocketError.unavailable("有技能或插件已不在可用目录中，请重新选择引用。")
            }
        }
        for span in spans where span.reference.type == "file" {
            let catalog = try await read(span.catalogPath, ReferenceCatalog.query(span.reference.name))
            guard catalog.contains(span.reference) else { throw PocketError.unavailable("引用的文件已不在这个目录中，请重新选择。") }
        }
        return prepared
    }
}
