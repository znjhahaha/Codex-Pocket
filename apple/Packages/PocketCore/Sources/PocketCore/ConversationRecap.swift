import Foundation

/// The last thing a reader had on record in a conversation. `place` counts the items of `turn` that were there, the
/// marked one included: a conversation read again from Codex's history may name its items differently, and then the
/// turn and the place still say where the reader was. `complete` is false for an item that was still being written.
public struct RecapMark: Equatable, Sendable {
    public var item: String
    public var turn: String
    public var place: Int
    public var complete: Bool
    public init(item: String, turn: String, place: Int, complete: Bool = true) {
        self.item = item; self.turn = turn; self.place = place; self.complete = complete
    }
    public var json: JSON { ["item": .string(item), "turn": .string(turn), "place": .integer(Int64(place)), "complete": .bool(complete)] }
    public static func read(_ value: JSON) -> RecapMark {
        RecapMark(item: value["item"].string, turn: value["turn"].string, place: Int(recapNumber(value["place"])), complete: recapFlag(value["complete"], true))
    }
}

/// An absence the reader is told about: what was on record when they left (`from`, at `left`), when they came back,
/// and, once the conversation has been read again, the last item that belongs to it (`until`). What arrives after
/// that happened in front of the reader and is not part of it.
public struct RecapSpan: Equatable, Sendable {
    public var from: RecapMark
    public var left: Int64
    public var back: Int64
    public var until: String?
    public init(from: RecapMark, left: Int64, back: Int64, until: String? = nil) {
        self.from = from; self.left = left; self.back = back; self.until = until
    }
    public var json: JSON {
        var value: JSON = ["from": from.json, "left": .integer(left), "back": .integer(back)]
        if let until { value["until"] = .string(until) }
        return value
    }
    public static func read(_ value: JSON) -> RecapSpan {
        RecapSpan(from: RecapMark.read(value["from"]), left: recapNumber(value["left"]), back: recapNumber(value["back"]), until: value["until"].optionalString)
    }
}

/// What is kept for one conversation: when it was last in front of the reader, what was on record then, and an absence not yet read or put away.
public struct RecapRecord: Equatable, Sendable {
    public var at: Int64
    public var seen: RecapMark?
    public var span: RecapSpan?
    public init(at: Int64, seen: RecapMark? = nil, span: RecapSpan? = nil) { self.at = at; self.seen = seen; self.span = span }
    public var json: JSON {
        var value: JSON = ["at": .integer(at)]
        if let seen { value["seen"] = seen.json }
        if let span { value["span"] = span.json }
        return value
    }
    /// The record as it is kept in the store: `{"at":…,"seen":{…},"span":{…}}`.
    public var text: String? { try? json.encoded() }
    /// A record read back from its text; nil where the text is not a record at all.
    public static func read(_ text: String) -> RecapRecord? {
        guard let value = try? JSON(text: text), case .object = value else { return nil }
        var record = RecapRecord(at: recapNumber(value["at"]))
        if case .object = value["seen"] { let seen = RecapMark.read(value["seen"]); if !seen.item.isEmpty { record.seen = seen } }
        if case .object = value["span"] { let span = RecapSpan.read(value["span"]); if !span.from.item.isEmpty { record.span = span } }
        return record
    }
}

/// How the latest turn of an absence stands.
public enum RecapTurn: String, Equatable, Sendable { case finished, failed, interrupted, running }

/// What happened in a conversation while its reader was away, counted from its items. `files` are the paths changed,
/// each once, in the order they were first changed; `commands` ran to an end and `failed` of them with a code other
/// than 0; `turns` finished well, and `last` is how the latest one stands. `items` are the new rows of any kind, and
/// `unseen` their keys in order, the first being where the reader takes up again.
public struct RecapSummary: Equatable, Sendable {
    public var awayMillis: Int64
    public var files: [String]
    public var commands: Int
    public var failed: Int
    public var turns: Int
    public var last: RecapTurn?
    public var items: Int
    public var unseen: [String]
    public init(awayMillis: Int64, files: [String], commands: Int, failed: Int, turns: Int, last: RecapTurn?, items: Int, unseen: [String]) {
        self.awayMillis = awayMillis; self.files = files; self.commands = commands; self.failed = failed
        self.turns = turns; self.last = last; self.items = items; self.unseen = unseen
    }
}

/// A row of the transcript as a recap sees it: its key and the items it holds; `folded` is a fold that opens into rows of its own.
/// `ConversationRow` maps to it as `RecapRow(id: row.id, keys: row.items.map(\.id), folded: row.processID != nil)`.
public struct RecapRow: Equatable, Sendable {
    public var id: String
    public var keys: [String]
    public var folded: Bool
    public init(id: String, keys: [String], folded: Bool = false) { self.id = id; self.keys = keys; self.folded = folded }
}

public enum ConversationRecaps {
    /// An absence shorter than this is not told about: the reader has hardly been away.
    public static let awayMilliseconds: Int64 = 180_000

    /// The last item on record now. One the phone only put there for a message on its way out is not on record yet.
    public static func mark(timeline: Timeline) -> RecapMark? {
        let items = timeline.items
        guard let index = items.lastIndex(where: { !$0.raw["_pocketOptimistic"].bool }) else { return nil }
        let last = items[index]
        var place = 0
        for item in items[...index] where item.turnID == last.turnID { place += 1 }
        return RecapMark(item: last.id, turn: last.turnID, place: place, complete: last.complete)
    }

    /// The absence to tell about as a conversation comes in front of its reader at `now`. Nothing for one never looked
    /// at, nor for one left less than `awayMilliseconds` ago. One told about before and neither read nor put away is
    /// still to be told about, and reaches to now when the reader has been away again.
    public static func arrive(record: RecapRecord?, now: Int64) -> RecapSpan? {
        guard let record else { return nil }
        let away = now - record.at >= awayMilliseconds
        if let span = record.span { return away ? RecapSpan(from: span.from, left: span.left, back: now, until: nil) : span }
        guard let seen = record.seen else { return nil }
        return away ? RecapSpan(from: seen, left: record.at, back: now) : nil
    }

    /// Where in `items` the part the reader has not seen begins; nil where that cannot be said.
    private static func start(_ items: [TimelineItem], _ timeline: Timeline, _ span: RecapSpan) -> Int? {
        let from = span.from
        if let at = items.firstIndex(where: { $0.id == from.item }) {
            // An item left half written has more to it now: it is read again.
            return from.complete ? at + 1 : at
        }
        let turn = items.indices.filter { items[$0].turnID == from.turn }
        if !turn.isEmpty {
            let at = from.complete ? from.place : from.place - 1
            return turn.indices.contains(at) ? turn[at] : turn[turn.count - 1] + 1
        }
        // The turn is not among those read any more. What is read is new only if all of it began after the reader left.
        guard let first = items.first, let began = timeline.turns[first.turnID]?.startedAtMilliseconds else { return nil }
        return began >= span.left ? 0 : nil
    }

    private static func exit(_ item: TimelineItem) -> Int? {
        switch item.raw["exitCode"] {
        case .integer(let value): return Int(value)
        case .unsigned(let value): return value <= UInt64(Int.max) ? Int(value) : nil
        case .number(let value):
            let rounded = value.rounded()
            return rounded.isFinite && rounded >= -9e18 && rounded <= 9e18 ? Int(rounded) : nil
        default: return nil
        }
    }

    static func changes(_ item: TimelineItem) -> Bool {
        item.kind == "fileChange" && item.complete && !["failed", "declined", "interrupted", "inProgress"].contains(item.raw["status"].string)
    }

    /// What `span` holds, or nil when nothing in it has come to an end: there is then nothing to tell.
    public static func summary(timeline: Timeline, span: RecapSpan) -> RecapSummary? {
        let items = timeline.items
        guard let start = start(items, timeline, span) else { return nil }
        let end = span.until.flatMap { key in items.lastIndex(where: { $0.id == key }) } ?? items.count - 1
        if start > end { return nil }
        let unseen = items[start...end].filter { recapVisible($0) && !silent($0) && $0.kind != "reasoning" }
        if !unseen.contains(where: \.complete) { return nil }
        var files: [String] = [], recordedFiles = Set<String>()
        var order: [String] = [], grouped: [String: [TimelineItem]] = [:]
        for item in unseen {
            if grouped[item.turnID] == nil { order.append(item.turnID) }
            grouped[item.turnID, default: []].append(item)
        }
        for turn in order {
            let own = grouped[turn] ?? []
            var changed = own.filter(changes)
            // A turn that lies wholly in the absence and kept no record of its edits still has its diff.
            if changed.isEmpty, let first = items.firstIndex(where: { $0.turnID == turn }), first >= start,
               let diff = own.last(where: { $0.kind == "turn/diff/updated" }) { changed = [diff] }
            for path in changed.flatMap(activityFiles) {
                let normalized = path.replacingOccurrences(of: "\\", with: "/")
                if !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, recordedFiles.insert(normalized).inserted { files.append(normalized) }
            }
        }
        let commands = unseen.filter { $0.kind == "commandExecution" && ($0.complete || exit($0) != nil) }
        func state(_ turn: String) -> RecapTurn? {
            let status = timeline.turns[turn]?.status
            if status == "failed" { return .failed }
            if status == "interrupted" { return .interrupted }
            if turn == timeline.activeTurn || status == "inProgress" { return .running }
            if status == "completed" || timeline.completedTurns.contains(turn) { return .finished }
            return nil
        }
        var turns: [String] = [], seenTurns = Set<String>()
        for item in unseen {
            if seenTurns.insert(item.turnID).inserted { turns.append(item.turnID) }
        }
        let failed = commands.filter { command in
            guard let code = exit(command), code != 0 else { return false }
            return !stoppedByReader(command)
        }.count
        return RecapSummary(awayMillis: max(0, span.back - span.left), files: files, commands: commands.count, failed: failed,
                            turns: turns.filter { state($0) == .finished }.count, last: turns.last.flatMap(state),
                            items: unseen.filter(\.complete).count, unseen: unseen.map(\.id))
    }

    /// `span` once the conversation has been read again: it ends with what is on record now. Nil when nothing came
    /// of the absence, and then nothing that happens later is told as if it had.
    public static func settled(timeline: Timeline, span: RecapSpan) -> RecapSpan? {
        var open = span; open.until = nil
        guard summary(timeline: timeline, span: open) != nil else { return nil }
        open.until = timeline.items.last?.id
        return open
    }

    /// The row to take up reading at: the one holding the earliest item not seen. A fold holds its items as well as
    /// the rows it opens into; where both hold the same item the row inside the fold is the place.
    public static func row(rows: [RecapRow], summary: RecapSummary) -> String? {
        var order: [String: Int] = [:]; order.reserveCapacity(summary.unseen.count * 2)
        for (index, key) in summary.unseen.enumerated() { order[key] = index }
        var best: RecapRow?
        var earliest = Int.max
        for row in rows {
            var first = Int.max
            for key in row.keys { if let at = order[key], at < first { first = at } }
            guard first != Int.max else { continue }
            if first < earliest || (first == earliest && best?.folded == true) { best = row; earliest = first }
        }
        return earliest == Int.max ? nil : best?.id
    }

    /// What the transcript shows: the same rule as `ConversationPresentation.visible` of the app's rows.
    static func recapVisible(_ item: TimelineItem) -> Bool {
        let hooks: Set<String> = ["hook", "hooks", "hookprompt", "hookstarted", "hookcompleted", "hook_started", "hook_completed", "hook_prompt"]
        return item.raw["pocketContextSource"].string != "runtime-environment" &&
            ![item.kind, item.raw["method"].string].contains { !hooks.isDisjoint(with: $0.lowercased().split(separator: "/").map(String.init)) }
    }

    /// A reply with nothing to show: no words, no questions and no part that is not text.
    static func silent(_ item: TimelineItem) -> Bool {
        guard item.kind == "agentMessage", item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              item.raw["questions"].array.isEmpty else { return false }
        return !item.raw["content"].array.contains { part in
            let type = part["type"].string
            return !type.isEmpty && !type.localizedCaseInsensitiveContains("text")
        }
    }

    /// A command the reader stopped in its terminal did not fail.
    static func stoppedByReader(_ item: TimelineItem) -> Bool {
        item.kind == "commandExecution" && item.raw["pocketStopped"].bool
    }

    /// The paths an item changed: a file change names them, and a turn's diff is split into the files it holds.
    static func activityFiles(_ item: TimelineItem) -> [String] {
        if item.kind == "fileChange" { return item.raw["changes"].array.map { $0["path"].string } }
        guard item.kind == "turn/diff/updated" else { return [] }
        let source = item.raw["params"]["diff"].string
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        // Swift reads "\r\n" as one Character, so a Windows diff is split only after both endings are one "\n".
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var starts: [Int] = []
        for (index, line) in lines.enumerated() where line.hasPrefix("diff --git ") { starts.append(index) }
        if starts.isEmpty {
            var old = 0, new = 0
            for (index, line) in lines.enumerated() {
                if let counts = hunk(line) { old = counts.old; new = counts.new; continue }
                if old > 0 || new > 0 {
                    if line.hasPrefix(" ") || line.hasPrefix("-") { old -= 1 }
                    if line.hasPrefix(" ") || line.hasPrefix("+") { new -= 1 }
                    continue
                }
                if line.hasPrefix("--- "), index + 1 < lines.count, lines[index + 1].hasPrefix("+++ ") { starts.append(index) }
            }
            if starts.isEmpty { starts = [0] }
        }
        var paths: [String] = []
        for (index, start) in starts.enumerated() {
            let end = index + 1 < starts.count ? starts[index + 1] : lines.count
            let lower = index == 0 ? 0 : start
            guard lower >= 0, lower <= end, end <= lines.count else { continue }
            let header = lines[lower..<end].prefix { !$0.hasPrefix("@@") }
            func named(_ marker: String) -> String? {
                guard let line = header.first(where: { $0.hasPrefix(marker) }) else { return nil }
                let rest = String(line.dropFirst(marker.count))
                return rest.components(separatedBy: "\t").first ?? rest
            }
            let after = named("+++ "), before = named("--- ")
            var path: String
            if let after, after != "/dev/null" { path = after }
            else if let before { path = before }
            else if let git = header.first(where: { $0.hasPrefix("diff --git ") }), let range = git.range(of: " b/") {
                path = String(git[range.upperBound...])
            } else { path = "" }
            if path.hasPrefix("a/") { path.removeFirst(2) }
            if path.hasPrefix("b/") { path.removeFirst(2) }
            paths.append(path)
        }
        return paths
    }

    /// The line counts of a unified diff hunk header, `@@ -a[,b] +c[,d] @@`, or nil for any other line. A side without
    /// a count is one line of that side.
    private static func hunk(_ line: String) -> (old: Int, new: Int)? {
        guard line.hasPrefix("@@ -") else { return nil }
        var rest = line.dropFirst(4)
        guard let space = rest.firstIndex(of: " ") else { return nil }
        let old = rest[..<space]
        rest = rest[rest.index(after: space)...]
        guard rest.hasPrefix("+") else { return nil }
        let after = rest.dropFirst()
        guard let end = after.firstIndex(of: " ") else { return nil }
        let new = after[..<end]
        guard let oldCount = hunkCount(old), let newCount = hunkCount(new) else { return nil }
        return (oldCount, newCount)
    }

    private static func hunkCount(_ part: Substring) -> Int? {
        let pieces = part.split(separator: ",", omittingEmptySubsequences: false)
        guard let start = pieces.first, Int(start) != nil else { return nil }
        if pieces.count == 1 { return 1 }
        guard pieces.count == 2, let count = Int(pieces[1]) else { return nil }
        return count
    }
}

/// How long the reader was away, in the two largest units that say it.
public func recapAway(_ millis: Int64) -> String {
    let minutes = max(0, millis) / 60_000
    let hours = minutes / 60
    let days = hours / 24
    if days > 0 { return hours % 24 > 0 ? "\(days) 天 \(hours % 24) 小时" : "\(days) 天" }
    if hours > 0 { return minutes % 60 > 0 ? "\(hours) 小时 \(minutes % 60) 分钟" : "\(hours) 小时" }
    return "\(minutes) 分钟"
}

/// What happened, a line for each kind of thing; a kind there was none of is not said. `waiting` is what waits for the reader now.
public func recapLines(summary: RecapSummary, waiting: Int) -> [String] {
    var lines: [String] = []
    if summary.commands > 0 {
        lines.append(summary.failed > 0 ? "运行了 \(summary.commands) 条命令，\(summary.failed) 条失败" : "运行了 \(summary.commands) 条命令")
    }
    let turns = summary.turns
    switch summary.last {
    case .running: lines.append(turns > 0 ? "完成 \(turns) 轮，最后一轮仍在进行" : "这一轮仍在进行")
    case .failed: lines.append(turns > 0 ? "完成 \(turns) 轮，最后一轮失败" : "这一轮失败了")
    case .interrupted: lines.append(turns > 0 ? "完成 \(turns) 轮，最后一轮已中断" : "这一轮已中断")
    case .finished, nil: if turns > 0 { lines.append("完成 \(turns) 轮") }
    }
    if waiting > 0 { lines.append("有 \(waiting) 件事等你处理") }
    if lines.isEmpty && summary.files.isEmpty { lines.append("新增 \(summary.items) 条记录") }
    return lines
}

private func recapNumber(_ value: JSON, _ fallback: Int64 = 0) -> Int64 {
    switch value {
    case .integer(let number): return number
    case .unsigned(let number): return number <= UInt64(Int64.max) ? Int64(number) : fallback
    case .number(let value):
        let rounded = value.rounded()
        return rounded.isFinite && rounded >= -9e18 && rounded <= 9e18 ? Int64(rounded) : fallback
    case .string(let text): return Int64(text) ?? fallback
    default: return fallback
    }
}

private func recapFlag(_ value: JSON, _ fallback: Bool = false) -> Bool {
    if case .bool(let flag) = value { return flag }
    return fallback
}
