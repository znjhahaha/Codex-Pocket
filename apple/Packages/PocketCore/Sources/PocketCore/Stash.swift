import Foundation

public struct StashTask: Identifiable, Hashable, Sendable {
    public var line: Int
    public var words: String
    public var done: Bool
    public var due: Date?
    public var id: Int { line }
}
public struct StashAttachment: Identifiable, Hashable, Sendable {
    public var name: String
    public var path: String
    public var image: Bool
    public var id: String { path }
    public var audio: Bool { ["m4a", "aac", "mp3", "wav"].contains(URL(fileURLWithPath: path).pathExtension.lowercased()) }
}
public struct StashNote: Codable, Hashable, Identifiable, Sendable {
    public var id: Int
    public var body: String { didSet { if body != oldValue { textRevision = UUID().uuidString } } }
    public var created: Date
    public var updated: Date
    public var pinned = false
    public var done = false
    public var remind: Date?
    public var explicitTitle: String? { didSet { if (explicitTitle ?? "") != (oldValue ?? "") { textRevision = UUID().uuidString } } }
    /// Optional for notes saved before AI support. Metadata-only edits keep this token.
    public var textRevision: String?
    public var project: String?
    public var progress: String?
    public var links: [StashConversationLink]?
    public init(id: Int, body: String, created: Date = Date(), updated: Date = Date()) {
        self.id = id; self.body = body; self.created = created; self.updated = updated
    }
    public var marker: String { "[Stash #\(id)]" }
    public var title: String { explicitTitle.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? StashText.title(body) }
    public var status: String {
        get { done ? "done" : ["ready", "doing"].contains(progress ?? "") ? progress! : "collect" }
        set { done = newValue == "done"; progress = newValue }
    }
    public var tasks: [StashTask] { StashText.tasks(body) }
    public var tags: [String] { StashText.tags(body) }
    public var attachments: [StashAttachment] { StashText.attachments(body) }
    public mutating func toggle(line: Int) {
        body = StashText.toggle(body, line: line); updated = Date()
        if StashText.onlyTasks(body) { if done && tasks.contains(where: { !$0.done }) { progress = "collect" }; done = tasks.allSatisfy(\.done) }
    }
}

public struct StashConversationLink: Codable, Hashable, Identifiable, Sendable {
    public var chat: String
    public var title: String
    public var project: String
    public var last: String
    public var at: Date
    public var id: String { chat }
    public init(chat: String, title: String, project: String, last: String, at: Date = Date()) {
        self.chat = chat; self.title = title; self.project = project; self.last = last; self.at = at
    }
}

public extension StashText {
    static func handoff(_ note: StashNote, worktree: Bool) -> String {
        note.marker + (worktree ? " 请在一个新的 git worktree 里实施这条需求。" : " 请直接在当前项目里实施这条需求。") + "完成后用一两句话说明做了什么。"
    }
}

public enum StashText {
    private static func matches(_ pattern: String, _ text: String) -> [NSTextCheckingResult] {
        (try? NSRegularExpression(pattern: pattern).matches(in: text, range: NSRange(text.startIndex..., in: text))) ?? []
    }
    private static func part(_ m: NSTextCheckingResult, _ index: Int, _ text: String) -> String {
        guard let range = Range(m.range(at: index), in: text) else { return "" }; return String(text[range])
    }
    private static let taskPattern = #"^(\s*[-*+] )\[([ xX])\](?: (.*))?$"#
    private static let duePattern = #"\s*⏰ ?(\d{4}-\d{1,2}-\d{1,2}[ T]\d{1,2}:\d{2})\s*$"#
    public static func tasks(_ body: String) -> [StashTask] {
        var fenced = false
        return body.components(separatedBy: "\n").enumerated().compactMap { index, line in
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { fenced.toggle(); return nil }
            guard !fenced, let m = matches(taskPattern, line).first else { return nil }
            var words = part(m, 3, line), due: Date?
            if let reminder = matches(duePattern, words).first {
                let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-M-d H:mm"; formatter.isLenient = false
                due = formatter.date(from: part(reminder, 1, words).replacingOccurrences(of: "T", with: " "))
                if due != nil, let range = Range(reminder.range, in: words) { words.removeSubrange(range) }
            }
            return StashTask(line: index, words: words, done: part(m, 2, line) != " ", due: due)
        }
    }
    public static func toggle(_ body: String, line: Int) -> String {
        guard let task = tasks(body).first(where: { $0.line == line }) else { return body }
        var lines = body.components(separatedBy: "\n")
        guard let m = matches(taskPattern, lines[line]).first, let range = Range(m.range(at: 2), in: lines[line]) else { return body }
        lines[line].replaceSubrange(range, with: task.done ? " " : "x")
        return lines.joined(separator: "\n")
    }
    public static func onlyTasks(_ body: String) -> Bool {
        let rows = Set(tasks(body).map(\.line)); guard !rows.isEmpty else { return false }
        return body.components(separatedBy: "\n").enumerated().allSatisfy { rows.contains($0.offset) || $0.element.trimmingCharacters(in: .whitespaces).isEmpty }
    }
    public static func quick(_ text: String, todo: Bool) -> String {
        text.components(separatedBy: "\n").map { line in
            if line.trimmingCharacters(in: .whitespaces).isEmpty || !matches(taskPattern, line).isEmpty || !attachments(line).isEmpty { return line }
            if line.hasPrefix("[]") { return "- [ ] " + line.dropFirst(2).trimmingCharacters(in: .whitespaces) }
            return todo ? "- [ ] \(line)" : line
        }.joined(separator: "\n")
    }
    public static func title(_ body: String) -> String {
        let text = preview(body).components(separatedBy: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? "灵感"
        return String(titleWords(text).prefix(80))
    }
    private static func titleWords(_ line: String) -> String {
        line.replacingOccurrences(of: #"^\s*(?:[-*+] \[[ xX]\] |[#>*-]+\s*)"#, with: "", options: .regularExpression)
    }
    public static func preview(_ body: String) -> String {
        body.replacingOccurrences(of: #"!?\[[^\]\n]*\]\(\d{1,9}/[A-Za-z0-9._-]{1,80}\)"#, with: "", options: .regularExpression)
            .components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n")
    }
    public static func tags(_ body: String) -> [String] {
        var seen = Set<String>()
        return matches(#"(?<![\w#&/])#([\p{L}_][\p{L}\p{N}_/-]{0,23})"#, body).map { part($0, 1, body) }.filter { seen.insert($0).inserted }
    }
    public static func cardExcerpt(_ body: String) -> String {
        var lines = preview(body).components(separatedBy: "\n")
        let overflow = titleWords(lines.removeFirst()).dropFirst(80)
        if !overflow.isEmpty { lines.insert(String(overflow), at: 0) }
        return lines.filter { line in
            let words = line.split(whereSeparator: \.isWhitespace)
            return !words.allSatisfy { word in
                word.first == "#" && tags(String(word)).first == String(word.dropFirst())
            }
        }.joined(separator: "\n")
    }
    public static func linkedNotes(in body: String, notes: [StashNote], excluding current: Int) -> [StashNote] {
        let titles = matches(#"\[\[([^\[\]\n]{1,80})\]\]"#, body).map { part($0, 1, body).trimmingCharacters(in: .whitespaces) }
        let ids = matches(#"(?<![\w#&])(?<!Stash )#(\d{1,9})\b"#, body).compactMap { Int(part($0, 1, body)) }
        let candidates = notes.filter { $0.id != current }
        let named = titles.compactMap { title in candidates.first { $0.title.caseInsensitiveCompare(title) == .orderedSame } }
        let numbered = ids.compactMap { id in candidates.first { $0.id == id } }
        var seen = Set<Int>()
        return (named + numbered).filter { seen.insert($0.id).inserted }
    }

    public struct LinkQuery {
        public let text: String
        fileprivate let range: NSRange

        public func completing(with note: StashNote, in body: String, useID: Bool = false) -> (text: String, caret: Int)? {
            guard let replaced = Range(range, in: body), body[replaced] == "[[" + text else { return nil }
            let prefix = body[..<replaced.lowerBound]
            let suffix = body[replaced.upperBound...]
            let needsID = useID || note.title.rangeOfCharacter(from: CharacterSet(charactersIn: "[]\n")) != nil
            let token = needsID ? ((prefix.last.map { !$0.isWhitespace } == true ? " " : "") + "#\(note.id)") : "[[\(note.title)]]"
            let space = suffix.first?.isWhitespace == true ? "" : " "
            let inserted = String(prefix) + token + space
            return (inserted + suffix, inserted.utf16.count + (suffix.first == " " ? 1 : 0))
        }
    }
    public static func linkQuery(in body: String, selection: NSRange) -> LinkQuery? {
        guard selection.length == 0, let caret = Range(selection, in: body)?.lowerBound else { return nil }
        let before = body[..<caret].suffix(42)
        guard let open = before.range(of: "[[", options: .backwards) else { return nil }
        let search = before[open.upperBound...]
        guard search.utf16.count <= 40, search.rangeOfCharacter(from: CharacterSet(charactersIn: "[]\r\n")) == nil else { return nil }
        return LinkQuery(text: String(search), range: NSRange(open.lowerBound..<caret, in: body))
    }
    public static func attachments(_ body: String) -> [StashAttachment] {
        matches(#"(!?)\[([^\]\n]*)\]\((\d{1,9}/[A-Za-z0-9._-]{1,80})\)"#, body).map { StashAttachment(name: part($0, 2, body), path: part($0, 3, body), image: part($0, 1, body) == "!") }
    }
    public static func markers(_ text: String) -> [Int] {
        var seen = Set<Int>()
        return matches(#"\[Stash #(\d{1,9})\]"#, text).compactMap { Int(part($0, 1, text)) }.filter { seen.insert($0).inserted }
    }
    public static func wire(_ text: String, notes: [StashNote]) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for id in markers(text) {
            guard let note = notes.first(where: { $0.id == id }), let range = value.range(of: note.marker) else { continue }
            let title = note.title.replacingOccurrences(of: "\n", with: " ")
            if !value[range.upperBound...].hasPrefix(" " + title) { value.insert(contentsOf: " " + title, at: range.upperBound) }
            let body = note.body.replacingOccurrences(of: #"!\[[^\]\n]*\]\([^)\s]+\)"#, with: "[图片]", options: .regularExpression)
            value += "\n\n灵感 #\(id)：\(title)" + body.components(separatedBy: "\n").map { "\n> " + $0 }.joined()
        }
        return value
    }
    public static func displayed(_ text: String) -> String {
        var result = text
        while let m = matches(#"(?:\n{2,}|^)灵感 #(\d{1,9})：([^\n]*)((?:\n>[^\n]*)*)\s*$"#, result).last,
              let range = Range(m.range, in: result), let id = Int(part(m, 1, result)), markers(String(result[..<range.lowerBound])).contains(id) {
            result = String(result[..<range.lowerBound])
        }
        return result
    }
    public static func remind(_ body: String, line: Int, at: Date?) -> String {
        var lines = body.components(separatedBy: "\n")
        guard tasks(body).contains(where: { $0.line == line }) else { return body }
        lines[line] = lines[line].replacingOccurrences(of: duePattern, with: "", options: .regularExpression)
        if let at { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"; lines[line] += " ⏰ " + f.string(from: at) }
        return lines.joined(separator: "\n")
    }
}
