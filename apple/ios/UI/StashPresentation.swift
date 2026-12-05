import Foundation
import PocketCore

/// StashHomeParts.kt: file notes by the day they were written, not last edited.
enum StashPresentation {
    static func day(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        return days <= 0 ? "今天" : days == 1 ? "昨天" : days < 7 ? "近 7 天" : "更早"
    }

    static func groups(_ notes: [StashNote], now: Date, calendar: Calendar = .current) -> [(String, [StashNote])] {
        let open = notes.filter { !$0.done }.sorted { $0.created == $1.created ? $0.id > $1.id : $0.created > $1.created }
        return ["置顶", "今天", "昨天", "近 7 天", "更早"].compactMap { heading in
            let items = open.filter { heading == "置顶" ? $0.pinned : !$0.pinned && day($0.created, now: now, calendar: calendar) == heading }
            return items.isEmpty ? nil : (heading, items)
        }
    }

    static func whenWritten(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 1 { return "刚刚" }
        if minutes < 60 { return "\(minutes) 分钟前" }
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        if calendar.isDate(date, inSameDayAs: now) { return String(format: "%d:%02d", parts.hour ?? 0, parts.minute ?? 0) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "昨天" }
        let short = "\(parts.month ?? 1)月\(parts.day ?? 1)日"
        return parts.year == calendar.component(.year, from: now) ? short : "\(parts.year ?? 0)年" + short
    }

    static func prose(_ note: StashNote) -> String {
        let tasks = Set(note.tasks.map(\.line))
        return StashText.preview(note.body.components(separatedBy: "\n").enumerated()
            .filter { !tasks.contains($0.offset) }.map(\.element).joined(separator: "\n"))
    }

    static func listedTasks(_ note: StashNote, openOnly: Bool) -> [StashTask] {
        openOnly ? note.tasks.filter { !$0.done } : note.tasks
    }

    static func tagQuery(_ text: String) -> String? {
        guard let range = text.range(of: #"(?:^|\s)#([\p{L}\p{N}_/-]{0,23})$"#, options: .regularExpression),
              let mark = text[range].lastIndex(of: "#") else { return nil }
        return String(text[text.index(after: mark)...])
    }

    static func tagOptions(_ notes: [StashNote], query: String) -> [String] {
        let counts = notes.flatMap(\.tags).reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        return counts.keys.sorted { counts[$0] == counts[$1] ? $0 < $1 : counts[$0, default: 0] > counts[$1, default: 0] }
            .filter { $0.lowercased().hasPrefix(query.lowercased()) && $0.caseInsensitiveCompare(query) != .orderedSame }.prefix(8).map { $0 }
    }

    static func removingAttachment(_ path: String, from body: String) -> String {
        guard let field = StashEditorText.fields(body).first(where: { $0.kind == .attachment && StashText.attachments($0.text).first?.path == path }) else { return body }
        let text = body as NSString
        var range = field.rawRange
        if NSMaxRange(range) < text.length, text.substring(with: NSRange(location: NSMaxRange(range), length: 1)) == "\n" { range.length += 1 }
        else if range.location > 0, text.substring(with: NSRange(location: range.location - 1, length: 1)) == "\n" { range.location -= 1; range.length += 1 }
        return text.replacingCharacters(in: range, with: "")
    }
}
