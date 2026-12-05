import Foundation

public enum StashAIAction: String, Codable, CaseIterable, Sendable {
    case clarify, polish, title
    public var label: String {
        switch self { case .clarify: return "说清楚"; case .polish: return "润色"; case .title: return "生成标题" }
    }
}

public struct StashAIJob: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public let note: Int
    public let action: StashAIAction
    public let body: String
    public let title: String?
    public let revision: String?
    public let start: Int?
    public let end: Int?
    public var attempt: Int
    public let created: Date
    public init(note: StashNote, action: StashAIAction, selection: NSRange? = nil) {
        id = UUID().uuidString; self.note = note.id; self.action = action
        body = note.body; title = note.explicitTitle; revision = note.textRevision
        if action == .polish, let selection, selection.length > 0, Range(selection, in: note.body) != nil {
            start = selection.location; end = NSMaxRange(selection)
        } else { start = nil; end = nil }
        attempt = 0; created = Date()
    }
    public var text: String {
        guard let start, let end, start >= 0, end > start, end <= body.utf16.count else { return body }
        return (body as NSString).substring(with: NSRange(location: start, length: end - start))
    }
    public func matches(_ note: StashNote) -> Bool {
        note.id == self.note && note.body == body && (note.explicitTitle ?? "") == (title ?? "") && note.textRevision == revision
    }
}

public enum StashAIOutcome: Equatable, Sendable {
    case applied(before: StashNote, after: StashNote)
    case failed(String)
    case retry(StashAIJob)
    case unchanged
}

/// Session-only undo authority for one accepted rewrite. A later text revision,
/// even one whose words were changed back, cannot use this authority.
public struct StashAIUndo: Equatable, Sendable {
    public let previousBody: String
    public let expected: StashNote
    public init?(before: StashNote, after: StashNote) {
        guard before.id == after.id, before.body != after.body, after.textRevision != nil else { return nil }
        previousBody = before.body; expected = after
    }
    public func matches(_ note: StashNote) -> Bool {
        note.id == expected.id && note.textRevision == expected.textRevision &&
            matchesDraft(body: note.body, title: note.explicitTitle ?? "")
    }
    public func matchesDraft(body: String, title: String) -> Bool {
        body == expected.body && title == (expected.explicitTitle ?? "")
    }
}

public struct StashAIUndoHistory: Sendable {
    private var records: [Int: StashAIUndo] = [:]
    public init() {}
    public subscript(_ id: Int) -> StashAIUndo? { records[id] }
    public mutating func remember(before: StashNote, after: StashNote) {
        records[after.id] = StashAIUndo(before: before, after: after)
    }
    public mutating func edited(_ id: Int, body: String, title: String) {
        if let record = records[id], !record.matchesDraft(body: body, title: title) { records.removeValue(forKey: id) }
    }
    public mutating func reconcile(_ notes: [StashNote]) {
        records = records.filter { id, record in notes.first(where: { $0.id == id }).map(record.matches) == true }
    }
    /// An asynchronous completion must not consume a newer rewrite's undo.
    public mutating func discard(_ record: StashAIUndo) {
        if records[record.expected.id] == record { records.removeValue(forKey: record.expected.id) }
    }
}

public enum StashAI {
    public static let stale = "正文已经改过，没有替换。需要的话请再试一次"
    public static let concurrentChange = "灵感已经更新，没有替换。需要的话请再试一次"
    public static func imageMarkers(_ text: String) -> [String] {
        let expression = try! NSRegularExpression(pattern: #"!\[[^\]\n]*\]\(([^)\s]+)\)"#)
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { (text as NSString).substring(with: $0.range) }
    }
    public static func keepsImages(_ original: String, _ result: String) -> Bool {
        var remaining = Dictionary(imageMarkers(result).map { ($0, 1) }, uniquingKeysWith: +)
        for marker in imageMarkers(original) {
            guard let count = remaining[marker], count > 0 else { return false }
            remaining[marker] = count - 1
        }
        return true
    }
    public static func evaluate(_ job: StashAIJob, result: String, latest: StashNote) -> StashAIOutcome {
        guard job.matches(latest) else { return .failed(stale) }
        let result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return .failed("模型没有返回内容") }
        var next = latest
        switch job.action {
        case .title:
            let first = result.components(separatedBy: .newlines)[0].trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"“”「」《》# "))
            // Kotlin's take(40) counts UTF-16 code units. Avoid retaining half a surrogate.
            var title = ""
            for scalar in first.unicodeScalars {
                guard title.utf16.count + (scalar.value > 0xFFFF ? 2 : 1) <= 40 else { break }
                title.unicodeScalars.append(scalar)
            }
            guard !title.isEmpty else { return .failed("模型没有给出标题") }
            next.explicitTitle = title
        case .polish:
            guard Double(result.utf16.count) <= Double(job.text.utf16.count) * 1.5 + 40 else { return .failed("结果比原文长太多，像是扩写，没有采用") }
            guard keepsImages(job.text, result) else { return .failed("结果丢了图片标记，没有采用") }
            if let start = job.start, let end = job.end {
                let range = NSRange(location: start, length: end - start)
                guard Range(range, in: latest.body) != nil, (latest.body as NSString).substring(with: range) == job.text else { return .failed("选中的文字已经变了，没有替换") }
                next.body = (latest.body as NSString).replacingCharacters(in: range, with: result)
            } else { next.body = result }
        case .clarify:
            guard keepsImages(job.text, result) else {
                if job.attempt == 0 { var retry = job; retry.id = UUID().uuidString; retry.attempt = 1; return .retry(retry) }
                return .failed("整理后的正文丢了图片，没有采用")
            }
            next.body = result
            if next.status == "collect" { next.status = "ready" }
        }
        guard next != latest else { return .unchanged }
        next.updated = Date()
        return .applied(before: latest, after: next)
    }
    public static func runtime(_ runtimes: [Runtime], capabilities: Set<String>, method: String? = nil) -> Runtime? {
        let eligible = runtimes.filter {
            $0.online && ["cli", "desktop"].contains($0.source) && !["managedHost", "desktopAuxiliary"].contains($0.role) &&
                (method == nil || capabilities.contains(method!) || $0.supports(method!))
        }
        return eligible.first { $0.source == "cli" } ?? eligible.first
    }
}

// All queue read/modify/write operations and result comparison run without suspension
// on the existing store actor; this introduces no second database or note store.
public extension PocketStore {
    func stashAIJobs() throws -> [StashAIJob] { try get([StashAIJob].self, bucket: "stashAI", key: "queue") ?? [] }
    func enqueueStashAI(_ job: StashAIJob) throws -> Bool {
        var jobs = try stashAIJobs()
        guard !job.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !jobs.contains(where: { $0.note == job.note && $0.action == job.action }) else { return false }
        jobs.append(job); try put(jobs, bucket: "stashAI", key: "queue"); return true
    }
    func removeStashAI(_ id: String) throws { try put(stashAIJobs().filter { $0.id != id }, bucket: "stashAI", key: "queue") }
    func applyStashAI(_ job: StashAIJob, result: String, invalidated: Bool = false) throws -> StashAIOutcome {
        var jobs = try stashAIJobs()
        guard jobs.contains(where: { $0.id == job.id }) else { return .unchanged }
        var outcome: StashAIOutcome
        if let latest = try notes().first(where: { $0.id == job.note }) {
            outcome = invalidated ? .failed(StashAI.stale) : StashAI.evaluate(job, result: result, latest: latest)
        } else { outcome = .unchanged }
        if case let .applied(before, after) = outcome, try !saveNote(after, ifCurrent: before) {
            outcome = .failed(StashAI.concurrentChange)
        }
        jobs.removeAll { $0.id == job.id }
        if case let .retry(next) = outcome { jobs.append(next) }
        try put(jobs, bucket: "stashAI", key: "queue")
        return outcome
    }
    func undoStashAI(_ record: StashAIUndo) throws -> StashNote? {
        guard let current = try notes().first(where: { $0.id == record.expected.id }), record.matches(current) else { return nil }
        var note = current
        note.body = record.previousBody; note.updated = Date()
        // Preserve the latest metadata; reject any cross-process write since this
        // read while the store holds SQLite's writer lock for compare-and-save.
        guard try saveNote(note, ifCurrent: current) else { return nil }
        return note
    }
}
