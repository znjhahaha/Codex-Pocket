import Foundation

/// One entry of the launcher's long-press menu: a conversation to go straight back into.
/// Port of Android `ConversationShortcuts.kt`.
public struct ConversationShortcut: Equatable, Sendable {
    public var key: String
    public var label: String
    public var long: String
    public init(key: String, label: String, long: String) { self.key = key; self.label = label; self.long = long }
}

public enum ConversationShortcuts {
    /// The launcher shows four or five entries in all, and one of them is "记一条".
    public static let slots = 3

    /// A chat's updated time in milliseconds, whether the computer sent seconds or milliseconds.
    public static func homeUpdatedAtMilliseconds(_ value: Int64) -> Int64 {
        if value <= 0 { return 0 }
        return value < 100_000_000_000 ? value * 1000 : value
    }

    public static func projectName(_ path: String) -> String {
        var trimmed = path
        while let last = trimmed.last, last == "\\" || last == "/" { trimmed.removeLast() }
        let afterSlash = trimmed.components(separatedBy: "/").last ?? trimmed
        let afterBackslash = afterSlash.components(separatedBy: "\\").last ?? afterSlash
        return afterBackslash.isEmpty ? path : afterBackslash
    }

    private static func singleLine(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// The newest conversations of the computer in use that are not archived, named by title with the project after
    /// it. The entries follow the conversations: one that is archived or gone leaves the menu.
    public static func pick(chats: [Chat], computer: String) -> [ConversationShortcut] {
        let eligible = chats.filter { !$0.archived && (computer.isEmpty || $0.key.computer == computer) }
            .sorted { first, second in
                let a = homeUpdatedAtMilliseconds(first.raw["updatedAt"].int), b = homeUpdatedAtMilliseconds(second.raw["updatedAt"].int)
                return a != b ? a > b : first.key.encoded < second.key.encoded
            }
        var seen = Set<String>()
        var result: [ConversationShortcut] = []
        for chat in eligible where seen.insert(chat.key.encoded).inserted {
            let title = singleLine(chat.raw["name"].string)
            let named = title.isEmpty ? "未命名对话" : title
            let project = projectName(chat.cwd).trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(ConversationShortcut(key: chat.key.encoded, label: String(named.prefix(24)),
                                               long: project.isEmpty ? String(named.prefix(48)) : String(named.prefix(36)) + " · " + project))
            if result.count == slots { break }
        }
        return result
    }
}
