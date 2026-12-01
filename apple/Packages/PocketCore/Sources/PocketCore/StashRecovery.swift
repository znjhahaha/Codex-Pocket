import Foundation

/// A capture owns one note and remembers a file as soon as addAttachment accepts it.
/// Retrying a failed note write links that same file instead of creating another.
public struct StashCaptureRecovery: Codable, Sendable {
    public private(set) var noteID: Int?
    private var assets: [String: String] = [:]
    private var order: [String] = []
    private var acceptedText: Set<String> = []
    public init() {}
    public mutating func accept(_ note: StashNote) { noteID = note.id; acceptedText.insert(note.body) }
    public mutating func acceptText(_ text: String) { acceptedText.insert(text) }
    public func marker(for id: String) -> String? { assets[id] }
    public mutating func acceptAsset(id: String, marker: String) {
        if assets[id] == nil { order.append(id) }
        assets[id] = marker
    }
    public func merging(into note: StashNote, additionalText: String = "") -> StashNote {
        var next = note
        if !additionalText.isEmpty, !acceptedText.contains(additionalText) {
            next.body += (next.body.isEmpty ? "" : "\n\n") + additionalText
        }
        for id in order {
            guard let marker = assets[id], let path = StashText.attachments(marker).first?.path,
                  !next.attachments.contains(where: { $0.path == path }) else { continue }
            next.body += (next.body.isEmpty ? "" : "\n\n") + marker
        }
        next.updated = Date(); return next
    }
}

public struct StashReminderCandidate: Sendable {
    public let id: String
    public let noteID: Int
    public let words: String
    public let date: Date
    public var signature: String { "\(date.timeIntervalSince1970):\(words)" }
}

public struct StashReminderPlan: Sendable {
    public let selected: [StashReminderCandidate]
    public let deferredCount: Int
    public static func candidates(notes: [StashNote]) -> [StashReminderCandidate] {
        var result: [StashReminderCandidate] = []
        for note in notes where !note.done {
            if let date = note.remind { result.append(.init(id: "stash:\(note.id):note", noteID: note.id, words: "", date: date)) }
            for task in note.tasks where !task.done {
                if let date = task.due { result.append(.init(id: "stash:\(note.id):\(task.line)", noteID: note.id, words: task.words, date: date)) }
            }
        }
        return result.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            if lhs.noteID != rhs.noteID { return lhs.noteID < rhs.noteID }
            return lhs.id < rhs.id
        }
    }
    public init(notes: [StashNote], now: Date, pending: [String: String], scheduled: [String: String], notified: [String: String], capacity: Int = 60) {
        let eligible = Self.candidates(notes: notes).filter { item in
            if notified[item.id] == item.signature { return false }
            // A pending overdue request still needs its delivery slot. Once the OS
            // removes an accepted, elapsed request, it must not starve later work.
            return item.date > now || scheduled[item.id] != item.signature || pending[item.id] == item.signature
        }
        selected = Array(eligible.prefix(max(0, min(60, capacity))))
        deferredCount = eligible.count - selected.count
    }
}

/// UTF-16 is the UIKit caret coordinate. Keep an anchor through intervening edits,
/// insert at a character boundary, and never replace the user's selected words.
public struct StashInsertionAnchor: Sendable {
    private let text: String
    private let offset: Int
    public init(text: String, utf16Offset: Int) { self.text = text; offset = max(0, min(text.utf16.count, utf16Offset)) }
    public func inserting(_ words: String, into current: String) -> (text: String, utf16Offset: Int) {
        let old = Array(text.utf16), new = Array(current.utf16)
        var prefix = 0, suffix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        while suffix < min(old.count, new.count) - prefix, old[old.count - suffix - 1] == new[new.count - suffix - 1] { suffix += 1 }
        let rebased: Int
        if offset < prefix { rebased = offset }
        else if offset >= old.count - suffix { rebased = new.count - (old.count - offset) }
        else { rebased = new.count - suffix }
        var safe = max(0, min(new.count, rebased))
        while safe > 0, Range(NSRange(location: safe, length: 0), in: current) == nil { safe -= 1 }
        let index = String.Index(utf16Offset: safe, in: current)
        var result = current; result.insert(contentsOf: words, at: index)
        return (result, safe + words.utf16.count)
    }
}
