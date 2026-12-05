import Foundation
import PocketCore

/// HomeState.kt: an exact directory on one computer is one project filter.
struct SessionsProject: Identifiable, Hashable {
    let computer: String
    let path: String
    var id: String { "\(computer.utf16.count):\(computer)\(path.utf16.count):\(path)" }
    var title: String { path.isEmpty ? "无项目" : SessionsPresentation.pathName(path) }
    init(_ chat: Chat) { computer = chat.key.computer; path = chat.cwd }
}

struct SessionsGroup: Identifiable {
    let id: String
    let title: String
    var path: String? = nil
    var chats: [Chat]
}

enum SessionsDirectoryRow: Identifiable {
    case group(SessionsGroup), chat(Chat)
    var id: String {
        switch self {
        case .group(let group): return "group:" + group.id
        case .chat(let chat): return "chat:" + chat.id
        }
    }
}

enum SessionsPresentation {
    static func directoryRows(_ groups: [SessionsGroup], collapsed: Set<String>) -> [SessionsDirectoryRow] {
        groups.flatMap { group in
            [SessionsDirectoryRow.group(group)] + (collapsed.contains(group.id) ? [] : group.chats.map(SessionsDirectoryRow.chat))
        }
    }
    static func pathName(_ path: String) -> String {
        path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
    }
    static func updated(_ chat: Chat) -> Double {
        let value = Double(chat.raw["updatedAt"].int)
        return value <= 0 ? 0 : value < 100_000_000_000 ? value * 1000 : value
    }
    static func ordered(_ chats: [Chat]) -> [Chat] {
        var seen = Set<String>()
        return chats.sorted { updated($0) == updated($1) ? $0.id < $1.id : updated($0) > updated($1) }
            .filter { seen.insert($0.id).inserted }
    }
    static func filtered(_ chats: [Chat], computer: String?, project: SessionsProject?, search: String, archived: Bool) -> [Chat] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return ordered(chats.filter {
            !$0.subagent && (computer == nil || $0.key.computer == computer) && $0.archived == archived &&
            (project == nil || SessionsProject($0) == project) &&
            (query.isEmpty || [$0.title, $0.cwd, preview($0.preview)].contains { $0.localizedCaseInsensitiveContains(query) })
        })
    }
    static func projects(_ chats: [Chat], computer: String?, selected: SessionsProject?) -> [SessionsProject] {
        var seen = Set<SessionsProject>()
        var result = ordered(chats.filter { !$0.subagent && (computer == nil || $0.key.computer == computer) })
            .map(SessionsProject.init).filter { seen.insert($0).inserted }
        if let selected, !seen.contains(selected) { result.insert(selected, at: 0) }
        return result
    }
    static func status(_ chat: Chat, pending: Set<String>) -> String {
        if pending.contains(chat.id) { return "pending" }
        let value = chat.raw["status"]["type"].optionalString ?? chat.raw["status"].string
        switch value.lowercased() {
        case "inprogress", "in_progress", "running", "active": return "inProgress"
        case "pending", "waiting", "waitingonapproval", "waitingonuserinput": return "pending"
        case "failed", "systemerror": return "failed"
        default: return "idle"
        }
    }
    static func groups(_ chats: [Chat], project: SessionsProject?, search: String, archived: Bool, pinned: Set<String>, pending: Set<String>) -> [SessionsGroup] {
        let sorted = ordered(chats)
        if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || archived {
            return sorted.isEmpty ? [] : [SessionsGroup(id: archived ? "archive" : "search", title: archived ? "已归档" : "搜索结果", chats: sorted)]
        }
        if project == nil {
            var result: [SessionsGroup] = []
            for chat in sorted {
                let project = SessionsProject(chat), key = "project:" + project.id
                if let index = result.firstIndex(where: { $0.id == key }) { result[index].chats.append(chat) }
                else { result.append(SessionsGroup(id: key, title: project.title, path: project.path.isEmpty ? nil : project.path, chats: [chat])) }
            }
            return result
        }
        return [("running", "运行中"), ("pinned", "置顶"), ("recent", "最近")].compactMap { id, title in
            let rows = sorted.filter {
                let group = status($0, pending: pending) == "inProgress" ? "running" : pinned.contains($0.id) ? "pinned" : "recent"
                return group == id
            }
            return rows.isEmpty ? nil : SessionsGroup(id: id, title: title, chats: rows)
        }
    }
    static func preview(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("# Files mentioned by the user:") {
            if let range = text.range(of: "## My request:", options: .backwards) { text = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines) }
            else {
                let expression = try? NSRegularExpression(pattern: #"(?:^|\s)## ([^:\n]+):"#)
                text = expression?.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in Range(match.range(at: 1), in: text).map { String(text[$0]) } }.joined(separator: "、") ?? ""
            }
        }
        let protocolText = #"(?im)(```|[<{]\s*[/!]?\s*(?:hook|system|developer|tool|function|environment_context|instructions|send_user_message_question_reply)|(?:^|\s)(?:hooks?/|hook(?:Prompt|Started|Completed|_prompt|_started|_completed)\b|(?:item|turn|thread)/(?:started|completed|updated|delta|error|failed)\b)|^\s*(?:(?:SessionStart|UserPromptSubmit|PreToolUse|PostToolUse|SubagentStop)\s*:|hooks?\s*[:/]|hook\s+(?:started|completed|prompt)\b)|["'](?:jsonrpc|method|params|tool_calls|hook_event_name)["']\s*:)"#
        guard !text.isEmpty, text.utf16.count <= 16_384, !text.hasPrefix("{"), !text.hasPrefix("["), text.range(of: protocolText, options: .regularExpression) == nil else { return "" }
        return String(text.filter { !$0.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0) }) }.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(160))
    }
    static func relativeTime(_ millis: Double, now: Date = Date(), calendar: Calendar = .current) -> String? {
        let date = Date(timeIntervalSince1970: millis / 1000), difference = now.timeIntervalSince(date)
        guard millis > 0, difference >= 0 else { return nil }
        let minutes = Int(difference / 60)
        if minutes < 1 { return "刚刚" }
        if minutes < 60 { return "\(minutes) 分钟前" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        if days == 0 { return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0) }
        if days == 1 { return "昨天" }
        if days < 7 { return "\(days) 天前" }
        let suffix = "\(parts.month ?? 0)/\(parts.day ?? 0)"
        return parts.year == calendar.component(.year, from: now) ? suffix : "\(parts.year ?? 0)/" + suffix
    }
}
