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
    public var body: String
    public var created: Date
    public var updated: Date
    public var pinned = false
    public var done = false
    public var remind: Date?
    public init(id: Int, body: String, created: Date = Date(), updated: Date = Date()) {
        self.id = id; self.body = body; self.created = created; self.updated = updated
    }
    public var marker: String { "[Stash #\(id)]" }
    public var title: String { StashText.title(body) }
    public var tasks: [StashTask] { StashText.tasks(body) }
    public var tags: [String] { StashText.tags(body) }
    public var attachments: [StashAttachment] { StashText.attachments(body) }
    public mutating func toggle(line: Int) {
        body = StashText.toggle(body, line: line); updated = Date()
        if StashText.onlyTasks(body) { done = tasks.allSatisfy(\.done) }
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
        return String(text.replacingOccurrences(of: #"^\s*(?:[-*+] \[[ xX]\] |[#>*-]+\s*)"#, with: "", options: .regularExpression).prefix(80))
    }
    public static func preview(_ body: String) -> String {
        body.replacingOccurrences(of: #"!?\[[^\]\n]*\]\(\d{1,9}/[A-Za-z0-9._-]{1,80}\)"#, with: "", options: .regularExpression)
            .components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n")
    }
    public static func tags(_ body: String) -> [String] {
        var seen = Set<String>()
        return matches(#"(?<![\w#&/])#([\p{L}_][\p{L}\p{N}_/-]{0,23})"#, body).map { part($0, 1, body) }.filter { seen.insert($0).inserted }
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
