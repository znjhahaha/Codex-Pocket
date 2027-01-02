import Foundation

/// A command a conversation left running: a dev server, a watcher, a long build. `processId` is Codex's own name for it
/// (never an OS PID) and the only thing a stop is addressed to; `itemId` is the command's row in the conversation,
/// which is where its output keeps arriving.
public struct RunningTerminal: Codable, Hashable, Sendable {
    public var processId: String
    public var itemId: String
    public var command: String
    public var cwd: String
    public var cpuPercent: Double?
    public var rssKb: Int64?
    /// Codex listed it just now. False: only the conversation's own rows say so, and they may be behind.
    public var listed: Bool
    public init(processId: String, itemId: String, command: String, cwd: String, cpuPercent: Double? = nil, rssKb: Int64? = nil, listed: Bool = false) {
        self.processId = processId; self.itemId = itemId; self.command = command; self.cwd = cwd
        self.cpuPercent = cpuPercent; self.rssKb = rssKb; self.listed = listed
    }
}

/// What is known of the open conversation's terminals. `supported` is nil until the computer has been asked, false
/// when its Codex (or the bridge it was started with) cannot say; then the conversation's rows are all there is.
public struct TerminalsState: Equatable, Sendable {
    public var chat: ThreadKey?
    public var listed: [RunningTerminal]
    public var supported: Bool?
    public var stopping: Set<String>
    public var readAt: Int64
    /// When each process was first seen, so that a command that is over in a moment is never announced.
    public var seenAt: [String: Int64]
    /// The panel is open: read more often, and keep the numbers moving.
    public var watched: Bool
    public init(chat: ThreadKey? = nil, listed: [RunningTerminal] = [], supported: Bool? = nil, stopping: Set<String> = [],
                readAt: Int64 = 0, seenAt: [String: Int64] = [:], watched: Bool = false) {
        self.chat = chat; self.listed = listed; self.supported = supported; self.stopping = stopping
        self.readAt = readAt; self.seenAt = seenAt; self.watched = watched
    }
}

/// A confirmed stop belongs to its native row and chat. Older preferences contained the row ID alone.
public struct StoppedTerminalRow: Hashable, Sendable {
    public var chat: ThreadKey?
    public var itemId: String
    public init(chat: ThreadKey?, itemId: String) { self.chat = chat; self.itemId = itemId }
    public func preference() -> String {
        guard let chat else { return itemId }
        return (try? JSON.array([.string(chat.encoded), .string(itemId)]).encoded()) ?? itemId
    }
    public static func fromPreference(_ value: String) -> StoppedTerminalRow {
        guard value.hasPrefix("[") else { return StoppedTerminalRow(chat: nil, itemId: value) }
        guard let row = try? JSON(text: value), row.array.count == 2, let chat = ThreadKey(encoded: row.array[0].string) else {
            return StoppedTerminalRow(chat: nil, itemId: value)
        }
        return StoppedTerminalRow(chat: chat, itemId: row.array[1].string)
    }
}

public enum ConversationTerminals {
    public static let list = "thread/backgroundTerminals/list"
    public static let stop = "thread/backgroundTerminals/terminate"
    /// A command still inside the turn that started it is called a terminal only once it has run this long.
    public static let settleMillis: Int64 = 4_000
    /// How often a list that has something in it is read again; with the panel open; and when it is empty.
    public static let busyMillis: Int64 = 5_000
    public static let watchedMillis: Int64 = 2_000
    public static let idleMillis: Int64 = 45_000
    /// The last lines of output the panel shows: enough to see where a server is, never a whole log.
    public static let tailLines = 60
    public static let tailChars = 6_000

    /// The mark on the row of a command the reader stopped from the panel. Local to this phone; never sent anywhere.
    public static let stopped = "pocketStopped"
    public static let stopItem = "pocketTerminalItem"
    public static let stoppedKept = 64

    public static func parse(_ row: JSON) -> RunningTerminal? {
        let process = row["processId"].string, item = row["itemId"].string
        if blank(process) || process.count > 64 || blank(item) { return nil }
        var cpu: Double?
        switch row["cpuPercent"] {
        case .number(let value): cpu = value
        case .integer(let value): cpu = Double(value)
        default: break
        }
        if let value = cpu, !(value.isFinite && value >= 0) { cpu = nil }
        var rss: Int64?
        if case .integer(let value) = row["rssKb"], value >= 0 { rss = value }
        return RunningTerminal(processId: process, itemId: item, command: row["command"].string, cwd: row["cwd"].string,
                               cpuPercent: cpu, rssKb: rss, listed: true)
    }

    /// A terminal the reader ended is not a command that failed, whatever exit code its end left behind.
    public static func stoppedByReader(_ item: TimelineItem) -> Bool {
        item.kind == "commandExecution" && item.raw[stopped].bool
    }

    /// The conversation with the rows of the commands in `itemIds` marked as stopped by the reader.
    public static func markStopped(_ timeline: Timeline, _ itemIds: Set<String>) -> Timeline {
        let targets = timeline.items.filter { $0.kind == "commandExecution" && itemIds.contains($0.itemID) && !$0.raw[stopped].bool }
        if itemIds.isEmpty || targets.isEmpty { return timeline }
        let ids = Set(targets.map(\.id))
        var result = timeline
        result.items = timeline.items.map { (item: TimelineItem) -> TimelineItem in
            guard ids.contains(item.id) else { return item }
            var marked = item
            marked.raw[stopped] = true
            return marked
        }
        return result
    }

    /// The command's row, wherever in the conversation it is.
    public static func item(_ timeline: Timeline, _ terminal: RunningTerminal) -> TimelineItem? {
        timeline.items.last { $0.kind == "commandExecution" && $0.itemID == terminal.itemId }
    }

    static func runningProcess(_ type: String, _ raw: JSON, _ status: String) -> Bool {
        type == "commandExecution" && !blank(raw["processId"].string) && status == "inProgress" && raw["exitCode"].isNull
    }

    private static func running(_ item: TimelineItem) -> Bool {
        !item.complete && runningProcess(item.kind, item.raw, item.raw["status"].string)
    }

    /// What the conversation's own rows show as still going, for a computer that cannot be asked.
    public static func observed(_ timeline: Timeline) -> [RunningTerminal] {
        var seen = Set<String>()
        var result: [RunningTerminal] = []
        for item in timeline.items where running(item) && item.turnID != timeline.activeTurn {
            let process = item.raw["processId"].string
            if seen.insert(process).inserted {
                result.append(RunningTerminal(processId: process, itemId: item.itemID, command: item.raw["command"].string, cwd: item.raw["cwd"].string))
            }
        }
        return result
    }

    /// The terminals to show. Codex's list wins where there is one; a command of the turn that is still running is
    /// left out until it has been going for `settleMillis`, so `npm test` does not raise and drop the capsule.
    public static func shown(_ state: TerminalsState, _ timeline: Timeline, _ chat: ThreadKey?, _ now: Int64) -> [RunningTerminal] {
        guard let chat else { return [] }
        if state.chat != chat || state.supported != true { return observed(timeline) }
        return state.listed.filter { terminal in
            let turn = item(timeline, terminal)?.turnID
            return turn == nil || turn != timeline.activeTurn || now - (state.seenAt[terminal.processId] ?? now) >= settleMillis
        }
    }

    /// The command as a reader knows it: Codex's own parse, or the script without its shell launcher.
    public static func display(_ timeline: Timeline, _ terminal: RunningTerminal) -> String {
        let raw = item(timeline, terminal)?.raw ?? .object([:])
        let command = terminal.command.isEmpty ? raw["command"].string : terminal.command
        let result = displayCommand(raw, command)
        return blank(result) ? terminal.command : result
    }

    /// The end of what the terminal has printed. Control sequences are taken out; they are a screen's, not a reader's.
    public static func tail(_ timeline: Timeline, _ terminal: RunningTerminal) -> String {
        guard let found = item(timeline, terminal) else { return "" }
        let output = commandOutput(found)
        let text = plain(String(output.suffix(tailChars * 2)))
        let lines = trimEnd(text).components(separatedBy: "\n")
        return String(lines.suffix(tailLines).joined(separator: "\n").suffix(tailChars))
    }

    static func commandOutput(_ item: TimelineItem) -> String {
        guard item.kind == "commandExecution" else { return "" }
        let raw = item.raw
        var command = raw["command"].string
        if blank(command) { command = raw.object.isEmpty ? String(item.text.prefix { $0 != "\n" }) : "" }
        let aggregated = raw["aggregatedOutput"].string
        var result: String
        if !blank(command) && item.text.hasPrefix(command) {
            let rest = item.text.dropFirst(command.count)
            result = rest.hasPrefix("\n\n") ? String(rest.dropFirst(2)) : String(rest)
        } else if !blank(item.text) { result = item.text } else { result = aggregated }
        return blank(result) ? aggregated : result
    }

    private static let escapes = try! NSRegularExpression(pattern: "\\u001B\\[[0-?]*[ -/]*[@-~]|\\u001B\\][^\\u0007\\u001B]*(\\u0007|\\u001B\\\\)|\\u001B[@-Z\\\\-_]")
    /// Colour and cursor sequences removed, and a line that was redrawn in place kept as its last drawing.
    public static func plain(_ text: String) -> String {
        let range = NSRange(location: 0, length: (text as NSString).length)
        let stripped = escapes.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
        let normalized = stripped.replacingOccurrences(of: "\r\n", with: "\n")
        return normalized.components(separatedBy: "\n").map { line in
            line.components(separatedBy: "\r").last ?? line
        }.joined(separator: "\n")
    }

    private static let localAuthority = #"(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1?])(?::|：)([0-9]{1,5})(?=$|[\s/?#<>"',;)\]}!，。；）]|\.(?=\s|$))"#
    private static let local = try! NSRegularExpression(pattern: "(?:https?://)?\(localAuthority)", options: [.caseInsensitive])
    // Take the whole URL before considering bare authorities: local-looking characters can be in
    // another host's URL path or query rather than an address the terminal advertised.
    private static let addresses = try! NSRegularExpression(pattern:
        #"(?<![\p{L}\p{N}_.@/%+\-])[a-z][a-z0-9+.-]*://[^\s<>"'，。；]+|(?<![\p{L}\p{N}_.@:/%+\-])"# + localAuthority, options: [.caseInsensitive])

    /// Ports a piece of output names on this computer itself, in the order they were named, latest last.
    public static func ports(_ text: String) -> [Int] {
        let source = plain(text)
        var found: [Int] = []
        for match in addresses.matches(in: source, options: [], range: NSRange(location: 0, length: (source as NSString).length)) {
            guard let whole = Range(match.range, in: source) else { continue }
            let value = String(source[whole])
            let full = NSRange(location: 0, length: (value as NSString).length)
            guard let head = local.firstMatch(in: value, options: [.anchored], range: full), head.numberOfRanges > 1,
                  let group = Range(head.range(at: 1), in: value), let port = Int(value[group]), (1...65535).contains(port) else { continue }
            found.append(port)
        }
        var seen = Set<Int>()
        var result: [Int] = []
        for port in found.reversed() where seen.insert(port).inserted { result.append(port) }
        return Array(result.reversed())
    }

    // A port a server was told to listen on, or said it listens on, without writing an address out.
    private static let flagged = try! NSRegularExpression(pattern: #"(?<![\w-])(?:--port|--listen|--http-port)(?:=|\s+)([0-9]{4,5})(?![\w.:-])|\bPORT=([0-9]{4,5})(?![\w.])|\bhttp\.server(?:\s+-\S+(?:\s+[^\s-]\S*)?)*\s+([0-9]{4,5})(?![\w.])"#)
    // `-p 3000` and `-l 3000` are a port only for something that serves: `mkdir -p 2026` and `git log -p` are not.
    private static let short = try! NSRegularExpression(pattern: #"(?<![\w-])-[pl](?:=|\s+)([0-9]{4,5})(?![\w.:-])"#)
    private static let serving = try! NSRegularExpression(pattern: #"\b(?:serve|server|http-server|live-server|vite|next|nuxt|astro|webpack|parcel|uvicorn|gunicorn|hypercorn|flask|runserver|rails|php|hugo|jekyll|storybook|wrangler|dev|start|preview)\b"#, options: [.caseInsensitive])
    private static let spoken = try! NSRegularExpression(pattern: #"\bport[:\s]+([0-9]{2,5})(?![\w.])"#, options: [.caseInsensitive])
    private static let httpServer = try! NSRegularExpression(pattern: #"\bhttp\.server\b"#)

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    private static func numbers(_ regex: NSRegularExpression, _ text: String) -> [Int] {
        var result: [Int] = []
        for match in regex.matches(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length)) {
            guard match.numberOfRanges > 1 else { continue }
            var value: Int?
            for index in 1..<match.numberOfRanges {
                if let group = Range(match.range(at: index), in: text), !group.isEmpty { value = Int(text[group]); break }
            }
            if let value, (1...65535).contains(value) { result.append(value) }
        }
        return result
    }

    /// The pages a terminal is serving, likeliest first: an address it printed (the latest one), a port it said it
    /// listens on, then the port its command line asked for. `python -m http.server 4173` prints no address at all
    /// once requests scroll its first line away, and names no host to begin with.
    public static func served(_ command: String, _ output: String) -> [Int] {
        let line = plain(command)
        let bare = matches(httpServer, line) && numbers(flagged, line).isEmpty ? [8000] : []
        let asked = numbers(flagged, line) + (matches(serving, line) ? numbers(short, line) : [])
        var seen = Set<Int>()
        var result: [Int] = []
        let ordered = Array(ports(output).reversed()) + Array(numbers(spoken, plain(output)).reversed()) + Array(ports(line).reversed()) + asked + bare
        for port in ordered where seen.insert(port).inserted { result.append(port) }
        return result
    }

    /// An event after which the list is worth reading again: a command began or ended, or a turn did.
    public static func touches(_ event: JSON) -> Bool {
        switch event["method"].string {
        case "item/started", "item/completed": return event["params"]["item"]["type"].string == "commandExecution"
        case "turn/completed", "turn/started", "item/commandExecution/terminalInteraction": return true
        default: return false
        }
    }

    /// When the list is due: at once after a change, often while something runs or is watched, seldom otherwise.
    public static func due(_ state: TerminalsState, _ chat: ThreadKey, dirty: Bool, now: Int64) -> Bool {
        if state.chat != chat || dirty || state.supported == nil { return true }
        let every: Int64 = state.watched ? watchedMillis : (!state.listed.isEmpty ? busyMillis : idleMillis)
        return now - state.readAt >= every
    }

    public static func memory(_ rssKb: Int64) -> String {
        if rssKb >= 1024 * 1024 { return String(format: "%.1f GB", Double(rssKb) / 1024.0 / 1024.0) }
        if rssKb >= 1024 { return "\(Int((Double(rssKb) / 1024.0).rounded())) MB" }
        return "\(rssKb) KB"
    }

    // MARK: - Command display

    // Codex launches every command through a shell; the launcher and its flags carry no meaning for a reader.
    private static let shells: Set<String> = ["pwsh", "powershell", "cmd", "bash", "zsh", "sh"]
    private static let scriptFlags: Set<String> = ["-command", "-c", "/c", "-lc"]

    /// Native `commandActions` first (what Codex itself shows), then the script without its shell launcher.
    static func displayCommand(_ raw: JSON, _ command: String) -> String {
        var parsed: [String] = []
        for action in raw["commandActions"].array {
            let text = trim(action["command"].string)
            if !text.isEmpty && !parsed.contains(text) { parsed.append(text) }
        }
        if !parsed.isEmpty { return parsed.joined(separator: " && ") }
        let text = trim(command)
        let quoted = text.hasPrefix("\"")
        let end: Int
        if quoted {
            let after = text.index(after: text.startIndex)
            if let close = text[after...].firstIndex(of: "\"") { end = text.distance(from: text.startIndex, to: close) } else { return text }
        } else if let space = text.firstIndex(of: " ") {
            end = text.distance(from: text.startIndex, to: space)
        } else { end = text.count }
        let start = quoted ? 1 : 0
        guard end >= start, let from = text.index(text.startIndex, offsetBy: start, limitedBy: text.endIndex),
              let to = text.index(text.startIndex, offsetBy: end, limitedBy: text.endIndex) else { return text }
        let executable = String(text[from..<to])
        let name = executable.components(separatedBy: "\\").last?.components(separatedBy: "/").last?.lowercased() ?? ""
        let base = name.hasSuffix(".exe") ? String(name.dropLast(4)) : name
        if !shells.contains(base) { return text }
        let restStart = min(text.count, end + (quoted ? 1 : 0))
        guard let restIndex = text.index(text.startIndex, offsetBy: restStart, limitedBy: text.endIndex) else { return text }
        var rest = trimStart(String(text[restIndex...]))
        var previousWasFlag = false
        for _ in 0..<10 {
            let parts = rest.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            let token = parts.first.map { String($0) } ?? ""
            let after = parts.count > 1 ? trimStart(String(parts[1])) : ""
            let flag = token.hasPrefix("-") || token.hasPrefix("/")
            if scriptFlags.contains(token.lowercased()) {
                let script = trim(after)
                var unquoted = script
                if script.count >= 2 && script.hasPrefix("\"") && script.hasSuffix("\"") {
                    // Launcher argv is JSON/C-style escaped inside double quotes.
                    unquoted = String(script.dropFirst().dropLast())
                        .replacingOccurrences(of: "\\\\", with: "\u{0}")
                        .replacingOccurrences(of: "\\\"", with: "\"")
                        .replacingOccurrences(of: "\u{0}", with: "\\")
                } else if script.count >= 2 && script.hasPrefix("'") && script.hasSuffix("'") {
                    unquoted = String(script.dropFirst().dropLast())
                }
                let cleaned = trim(unquoted)
                return cleaned.isEmpty ? text : cleaned
            } else if flag {
                previousWasFlag = true
            } else if previousWasFlag {
                previousWasFlag = false // value of an option such as -ExecutionPolicy Bypass
            } else {
                return text
            }
            if after.isEmpty { return text }
            rest = after
        }
        return text
    }

    // MARK: - Text helpers

    private static func blank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func trimStart(_ text: String) -> String {
        let index = text.firstIndex { !$0.isWhitespace } ?? text.endIndex
        return String(text[index...])
    }

    private static func trimEnd(_ text: String) -> String {
        let index = text.lastIndex { !$0.isWhitespace }.map { text.index(after: $0) } ?? text.startIndex
        return String(text[..<index])
    }
}
