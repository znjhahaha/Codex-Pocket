import Foundation

public struct DraftAttachment: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var input: JSON
    public var name: String
    public init(id: String = UUID().uuidString, input: JSON, name: String) {
        self.id = id; self.input = input; self.name = name
    }
}

public struct AttachmentDraft: Codable, Equatable, Sendable {
    public var items: [DraftAttachment]
    public var revision: UInt64
    public var consumed: Set<String>
    public init(items: [DraftAttachment] = [], revision: UInt64 = 0, consumed: Set<String> = []) {
        self.items = items; self.revision = revision; self.consumed = consumed
    }
    public mutating func consume(_ ids: Set<String>) {
        consumed.formUnion(ids)
        items.removeAll { consumed.contains($0.id) }
    }
}
