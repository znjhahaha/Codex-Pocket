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
        let safe = Self.boundary(in: current, offset: rebased, forward: false)
        let index = String.Index(utf16Offset: safe, in: current)
        var result = current; result.insert(contentsOf: words, at: index)
        return (result, Self.boundary(in: result, offset: safe + words.utf16.count, forward: true))
    }
    private static func boundary(in text: String, offset: Int, forward: Bool) -> Int {
        let wanted = max(0, min(text.utf16.count, offset))
        var position = 0
        for character in text {
            let next = position + String(character).utf16.count
            if wanted < next { return wanted == position || !forward ? position : next }
            position = next
        }
        return position
    }
}

/// Consecutive prose stays in one native text view, including blank paragraphs.
/// Task fields expose their words while retaining their marker and reminder.
public struct StashEditorField: Identifiable, Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable { case prose, task, attachment }
    public let kind: Kind
    public let firstLine: Int
    public let rawRange: NSRange
    public let contentRange: NSRange
    public let text: String
    public let prefix: String
    public let suffix: String
    public var id: String { "\(kind.rawValue):\(firstLine)" }
    public func contains(_ offset: Int) -> Bool { offset >= rawRange.location && offset <= NSMaxRange(rawRange) }
    public func localSelection(_ selection: NSRange) -> NSRange {
        let start = max(0, min(text.utf16.count, selection.location - contentRange.location))
        let end = max(start, min(text.utf16.count, NSMaxRange(selection) - contentRange.location))
        return NSRange(location: start, length: end - start)
    }
}

public enum StashEditorText {
    public struct Edit: Sendable {
        public let body: String
        public let selection: NSRange
    }
    public static func fields(_ body: String) -> [StashEditorField] {
        let lines = body.components(separatedBy: "\n")
        let tasks = Dictionary(uniqueKeysWithValues: StashText.tasks(body).map { ($0.line, $0) })
        func isAttachment(_ line: String) -> Bool {
            guard let attachment = StashText.attachments(line).first else { return false }
            let marker = "\(attachment.image ? "!" : "")[\(attachment.name)](\(attachment.path))"
            return line.trimmingCharacters(in: .whitespaces) == marker
        }
        var result: [StashEditorField] = [], line = 0, offset = 0
        while line < lines.count {
            let first = line, start = offset
            if let task = tasks[line] {
                let raw = lines[line]
                let prefixRange = raw.range(of: #"^\s*[-*+] \[[ xX]\] ?"#, options: .regularExpression)!
                let prefix = String(raw[..<prefixRange.upperBound])
                let suffix = (raw as NSString).substring(from: prefix.utf16.count + task.words.utf16.count)
                result.append(.init(kind: .task, firstLine: line, rawRange: NSRange(location: start, length: raw.utf16.count),
                                    contentRange: NSRange(location: start + prefix.utf16.count, length: task.words.utf16.count), text: task.words, prefix: prefix, suffix: suffix))
                offset += raw.utf16.count + 1; line += 1
            } else if isAttachment(lines[line]) {
                let raw = lines[line], range = NSRange(location: start, length: lines[line].utf16.count)
                if result.isEmpty || result.last?.kind == .attachment {
                    let insertion = NSRange(location: start, length: 0)
                    result.append(.init(kind: .prose, firstLine: line, rawRange: insertion, contentRange: insertion, text: "", prefix: "", suffix: "\n"))
                }
                result.append(.init(kind: .attachment, firstLine: line, rawRange: range, contentRange: range, text: raw, prefix: "", suffix: ""))
                offset += raw.utf16.count + 1; line += 1
            } else {
                repeat { offset += lines[line].utf16.count + 1; line += 1 }
                while line < lines.count && tasks[line] == nil && !isAttachment(lines[line])
                let text = lines[first..<line].joined(separator: "\n"), range = NSRange(location: start, length: offset - start - 1)
                result.append(.init(kind: .prose, firstLine: first, rawRange: range, contentRange: range, text: text, prefix: "", suffix: ""))
            }
        }
        if result.last?.kind == .attachment {
            let insertion = NSRange(location: body.utf16.count, length: 0)
            result.append(.init(kind: .prose, firstLine: lines.count, rawRange: insertion, contentRange: insertion, text: "", prefix: "\n", suffix: ""))
        }
        return result
    }

    /// Atomically maps the native value and selection back into the document.
    /// New task prefixes and the first task's reminder are counted in the caret.
    public static func edit(_ body: String, field: StashEditorField, text: String, selection: NSRange) -> Edit {
        let changed: String
        let local: NSRange
        if field.kind == .task, field.text.isEmpty, text == "\n", selection == NSRange(location: 1, length: 0) {
            changed = ""; local = NSRange(location: 0, length: 0)
        } else if field.kind == .task {
            let parts = text.components(separatedBy: "\n")
            let prefix = field.prefix.hasSuffix(" ") ? field.prefix : field.prefix + " "
            let continuation = prefix.replacingOccurrences(of: #"\[[ xX]\]"#, with: "[ ]", options: .regularExpression)
            changed = prefix + parts[0] + field.suffix + parts.dropFirst().map { "\n" + continuation + $0 }.joined()
            func map(_ value: Int) -> Int {
                let offset = max(0, min(text.utf16.count, value))
                let breaks = (text as NSString).substring(to: offset).filter { $0 == "\n" }.count
                return prefix.utf16.count + offset + breaks * continuation.utf16.count + (breaks > 0 ? field.suffix.utf16.count : 0)
            }
            let start = map(selection.location), end = map(NSMaxRange(selection))
            local = NSRange(location: start, length: max(0, end - start))
        } else {
            changed = field.prefix + text + field.suffix
            let start = max(0, min(text.utf16.count, selection.location)), end = max(start, min(text.utf16.count, NSMaxRange(selection)))
            local = NSRange(location: field.prefix.utf16.count + start, length: end - start)
        }
        let next = (body as NSString).replacingCharacters(in: field.rawRange, with: changed)
        return Edit(body: next, selection: NSRange(location: field.rawRange.location + local.location, length: local.length))
    }
}
