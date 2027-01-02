import Foundation

// Android `data/TurnChangeSummary.kt` + `data/NativeActivityFiles.kt`: what one finished turn changed.
//
// How the app puts it to use (Android `ui/TurnChangesCard.kt`'s `rememberTurnChangeCards`):
//   1. `turnChangeSummaries(model.timeline)` reads the timeline's items, `completedTurns`, `turns` and `activeTurn`.
//      Pass the full `Timeline`: a timeline rebuilt only from `items`/`turns`/`activeTurn` (as
//      `ConversationProjectionInput.rows()` does) still works when every turn carries its status in `turns`.
//   2. `changeSummaryRows(timeline:rows:)` takes the transcript rows as `RecapRow` (PocketCore cannot see the app's
//      `ConversationRow`). Map them as the recap does in `ConversationView.swift`:
//          rows.map { RecapRow(id: $0.id, keys: $0.items.map(\.id), folded: $0.processID != nil) }
//      The result is keyed by the row the card belongs after: the last visible row holding an item of that turn.
//   3. Drop a summary whose turn is running again before drawing it (Android keeps the previous value while it
//      recomputes, so a terminal card must not outlive the snapshot that says the turn is running):
//          summary.turnId != timeline.activeTurn && timeline.turns[summary.turnId]?.status != "inProgress"
//   4. Draw `TurnChangesCard(summary:onDetail:)` (ios/UI/TurnChangesCard.swift) after that row. `onDetail` receives a
//      `TimelineItem` whose `diff` is the review of every file (`summary.review()`) or of one (`summary.review(file:)`).

/// One changed file of a turn (Android `ActivityFile`): its path, how it changed, its diff, and the line counts read
/// from that diff when the file is made. A new value is made for every copy, as Kotlin's `data class copy` does, so
/// the counts always belong to the diff they were read from.
public struct ChangedFile: Hashable, Identifiable, Sendable {
    public let id: String
    public let path: String
    public let kind: String
    public let diff: String
    public let additions: Int
    public let deletions: Int

    public init(id: String, path: String, kind: String, diff: String) {
        self.id = id; self.path = path; self.kind = kind; self.diff = diff
        let stats = changeDiffStats(diff)
        additions = stats.additions; deletions = stats.deletions
    }
}

/// What one turn changed (Android `TurnChangeSummary`). `cumulative` is true when a native `turn/diff/updated`
/// snapshot, not the recorded edits, is the source. `counted` are the files whose line counts can be read;
/// `additions` and `deletions` sum those, and `hasUnknownCounts` says some file could not be counted.
public struct TurnChangeSummary: Hashable, Identifiable, Sendable {
    public let turnId: String
    public let files: [ChangedFile]
    public let cumulative: Bool
    public let counted: [ChangedFile]
    public let additions: Int
    public let deletions: Int
    public let hasUnknownCounts: Bool

    public var id: String { turnId }

    public init(turnId: String, files: [ChangedFile], cumulative: Bool) {
        self.turnId = turnId; self.files = files; self.cumulative = cumulative
        let counted = files.filter(changeLineCountsKnown)
        self.counted = counted
        additions = counted.reduce(0) { $0 + $1.additions }
        deletions = counted.reduce(0) { $0 + $1.deletions }
        hasUnknownCounts = counted.count != files.count
    }

    /// The item a detail view shows: every file, or just `file`. Each change is named `update` whatever its kind, so
    /// the detail reads it as a diff of the file. On Android the identity lives in `TimelineItem`'s own fields; here
    /// `id`, `type` and `status` go into `raw`, which is where `TimelineItem.id`, `.kind` and the detail read them.
    public func review(file: ChangedFile? = nil) -> TimelineItem {
        let entries = file.map { [$0] } ?? files
        let changes: [JSON] = entries.map { entry in
            .object(["path": .string(entry.path), "kind": .string("update"), "diff": .string(entry.diff)])
        }
        var raw: JSON = ["id": .string("pocket-change-summary"), "type": "fileChange", "status": "completed"]
        raw["changes"] = .array(changes)
        return TimelineItem(turnID: turnId, raw: raw, complete: true)
    }
}

/// Whether a file's diff says how many lines it added and removed: it must carry a hunk header, must not be binary
/// (a NUL byte, or git's binary patch markers), and a plain source line that looks like a header inside a hunk still
/// counts as a change. Android `changeLineCountsKnown`.
public func changeLineCountsKnown(_ file: ChangedFile) -> Bool {
    let lines = changeLines(file.diff)
    return lines.contains { $0.hasPrefix("@@ ") } &&
        !file.diff.contains(Character("\u{0}")) &&
        !lines.contains { $0 == "GIT binary patch" || ($0.hasPrefix("Binary files ") && $0.hasSuffix(" differ")) }
}

/// The change summary of every finished turn, in the order their first item appears in the timeline. A turn still
/// active, unknown to `completedTurns` and to `turns`, or marked `inProgress` never claims completion. A native
/// cumulative diff replaces earlier snapshots and recorded edits; when there is none, recorded file changes are the
/// fallback, failures and unfinished changes excluded. Files are deduplicated by path with `\` read as `/`, keeping
/// the last record's path and merging the diffs of the records. Android `turnChangeSummaries`.
public func turnChangeSummaries(_ timeline: Timeline) -> [TurnChangeSummary] {
    var terminal = timeline.completedTurns
    for turn in timeline.turns.values where ["completed", "failed", "interrupted"].contains(turn.status) {
        terminal.insert(turn.id)
    }
    // Kotlin's groupBy keeps first-appearance order; a Swift dictionary does not, so keep the order apart.
    var order: [String] = []
    var grouped: [String: [TimelineItem]] = [:]
    for item in timeline.items {
        if grouped[item.turnID] == nil { order.append(item.turnID) }
        grouped[item.turnID, default: []].append(item)
    }
    var result: [TurnChangeSummary] = []
    for turn in order {
        guard let items = grouped[turn] else { continue }
        if !terminal.contains(turn) || timeline.activeTurn == turn || timeline.turns[turn]?.status == "inProgress" { continue }
        let cumulative = items.last(where: changeIsSnapshot)
        let records: [ChangedFile]
        if let cumulative {
            records = changedFiles(cumulative)
        } else {
            var built: [ChangedFile] = []
            for item in items where item.kind == "fileChange" && item.complete
                && !["failed", "declined", "interrupted", "inProgress"].contains(item.raw["status"].string) {
                // As on Android, the index is the file's place in the list `changedFiles` returned, and it is used to
                // read the matching entry of the raw `changes` array (an element that is not an object is skipped by
                // `changedFiles` but keeps its raw place).
                let changes = item.raw["changes"].array
                for (index, file) in changedFiles(item).enumerated() {
                    let change: JSON
                    if index < changes.count, case .object = changes[index] { change = changes[index] } else { change = .object([:]) }
                    let nestedMove = changeString(change["kind"]["movePath"])
                    let move = changeBlank(nestedMove) ? changeString(change["movePath"]) : nestedMove
                    let rawDiff = changeString(change["diff"])
                    let binary = changeBinary(rawDiff)
                    built.append(ChangedFile(id: file.id, path: changeBlank(move) ? file.path : move,
                                             kind: changeBlank(move) ? file.kind : "rename",
                                             diff: binary ? rawDiff : file.diff))
                }
            }
            records = built
        }
        var keys: [String] = []
        var samePath: [String: [ChangedFile]] = [:]
        for record in records where !changeBlank(record.path) {
            let key = record.path.replacingOccurrences(of: "\\", with: "/")
            if samePath[key] == nil { keys.append(key) }
            samePath[key, default: []].append(record)
        }
        var files: [ChangedFile] = []
        for (index, key) in keys.enumerated() {
            guard let sameFile = samePath[key], let last = sameFile.last else { continue }
            let diff = cumulative != nil ? last.diff : sameFile.map(\.diff).joined(separator: "\n\n")
            files.append(ChangedFile(id: "summary:\(index)", path: last.path, kind: last.kind, diff: diff))
        }
        if !files.isEmpty { result.append(TurnChangeSummary(turnId: turn, files: files, cumulative: cumulative != nil)) }
    }
    return result
}

/// The change summaries keyed by the row they follow: each attaches once to the final visible row holding an item of
/// that turn, including a folded tool-only turn (Android `changeSummaryRows`). `rows` are the transcript rows as
/// `RecapRow` (`id` the row key, `keys` the ids of the items it holds); the turn of a key is read from
/// `timeline.items`, so `rows` must come from the same timeline.
public func changeSummaryRows(timeline: Timeline, rows: [RecapRow]) -> [String: [TurnChangeSummary]] {
    var turnByKey: [String: String] = [:]
    for item in timeline.items { turnByKey[item.id] = item.turnID }
    var cards: [String: [TurnChangeSummary]] = [:]
    for summary in turnChangeSummaries(timeline) {
        guard let row = rows.last(where: { row in row.keys.contains { turnByKey[$0] == summary.turnId } }) else { continue }
        cards[row.id, default: []].append(summary)
    }
    return cards
}

/// The files an item changed (Android `activityFiles`). A `fileChange` names them in `changes`; an added or deleted
/// file sent as bare content gets a hunk so it reads as all-added or all-removed lines. A `turn/diff/updated` is split
/// into the files it holds by its `diff --git` lines, or by its `--- ` / `+++ ` pairs (or hunk positions) when it has
/// none. Named `changedFiles` here: `ConversationRecaps.activityFiles` already takes that name for paths only.
public func changedFiles(_ item: TimelineItem) -> [ChangedFile] {
    if item.kind == "fileChange" {
        var files: [ChangedFile] = []
        for (index, element) in item.raw["changes"].array.enumerated() {
            guard case .object(let object) = element else { continue }
            let change = JSON.object(object)
            let kind = changePrimitiveContent(change["kind"]) ?? change["kind"]["type"].string
            files.append(ChangedFile(id: "file:\(index)", path: changeString(change["path"]), kind: kind,
                                     diff: wholeFileDiff(kind: kind, diff: changeString(change["diff"]))))
        }
        return files
    }
    guard item.kind == "turn/diff/updated" else { return [] }
    let source = changeString(item.raw["params"]["diff"])
    if changeBlank(source) { return [] }
    let lines = changeLines(source)
    var starts: [Int] = []
    for (index, line) in lines.enumerated() where line.hasPrefix("diff --git ") { starts.append(index) }
    if starts.isEmpty {
        var old = 0, new = 0
        for (index, line) in lines.enumerated() {
            if let counts = changeHunkCounts(line) {
                old = counts.old; new = counts.new
                continue
            }
            if old > 0 || new > 0 {
                if line.hasPrefix(" ") || line.hasPrefix("-") { old -= 1 }
                if line.hasPrefix(" ") || line.hasPrefix("+") { new -= 1 }
                continue
            }
            if line.hasPrefix("--- "), index + 1 < lines.count, lines[index + 1].hasPrefix("+++ ") { starts.append(index) }
        }
        if starts.isEmpty { starts = [0] }
    }
    var files: [ChangedFile] = []
    for (index, start) in starts.enumerated() {
        let end = index + 1 < starts.count ? starts[index + 1] : lines.count
        let block = Array(lines[(index == 0 ? 0 : start)..<end])
        let header = block.prefix { !$0.hasPrefix("@@") }
        func named(_ marker: String) -> String? {
            guard let line = header.first(where: { $0.hasPrefix(marker) }) else { return nil }
            return changeBeforeTab(String(line.dropFirst(marker.count)))
        }
        let after = named("+++ ")
        let before = named("--- ")
        var path = ""
        if let after, after != "/dev/null" { path = after }
        else if let before { path = before }
        else if let git = header.first(where: { $0.hasPrefix("diff --git ") }) { path = changeAfter(git, " b/") }
        if path.hasPrefix("a/") { path.removeFirst(2) }
        if path.hasPrefix("b/") { path.removeFirst(2) }
        let kind: String
        if before == "/dev/null" { kind = "add" }
        else if after == "/dev/null" { kind = "delete" }
        else if header.contains(where: { $0.hasPrefix("rename to ") }) { kind = "rename" }
        else { kind = "update" }
        files.append(ChangedFile(id: "diff:\(index)", path: path, kind: kind, diff: block.joined(separator: "\n")))
    }
    return files
}

// MARK: - File-private helpers (Android `NativeActivityFiles.kt` internals)

/// Kotlin's `lineSequence()`: lines end at CRLF, LF or CR. An empty string is one empty line, as in Kotlin.
private func changeLines(_ text: String) -> [String] {
    if text.isEmpty { return [""] }
    let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    return normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
}

private func changeBlank(_ value: String) -> Bool { value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

/// A JSON primitive's content as Kotlin's `JsonPrimitive.contentOrNull` reads it; nil for null and containers.
private func changePrimitiveContent(_ value: JSON) -> String? {
    switch value {
    case .string(let text): return text
    case .bool(let flag): return flag ? "true" : "false"
    case .integer(let number): return String(number)
    case .unsigned(let number): return String(number)
    case .number(let number): return String(number)
    case .null, .array, .object: return nil
    }
}

/// Kotlin `JsonObject.string(key)`: the primitive's content, or "" for anything else.
private func changeString(_ value: JSON) -> String { changePrimitiveContent(value) ?? "" }

/// Kotlin `String.substringBefore('\t')`.
private func changeBeforeTab(_ text: String) -> String {
    guard let index = text.firstIndex(of: "\t") else { return text }
    return String(text[..<index])
}

/// Kotlin `String.substringAfter(marker)`: the original text when the marker is not found.
private func changeAfter(_ text: String, _ marker: String) -> String {
    guard let range = text.range(of: marker) else { return text }
    return String(text[range.upperBound...])
}

private func changeBinary(_ diff: String) -> Bool {
    diff.contains(Character("\u{0}")) || changeLines(diff).contains {
        $0 == "GIT binary patch" || ($0.hasPrefix("Binary files ") && $0.hasSuffix(" differ"))
    }
}

/// Android's `unifiedHunk` regex `^@@ -\d+(?:,(\d+))? \+\d+(?:,(\d+))? @@.*`, matched against the whole line. A side
/// without a count is one line; a count too large for an Int is one line as well (`toIntOrNull() ?: 1`).
private func changeHunkCounts(_ line: String) -> (old: Int, new: Int)? {
    let scalars = Array(line.unicodeScalars)
    var index = 0
    func take(_ text: String) -> Bool {
        let wanted = Array(text.unicodeScalars)
        guard index + wanted.count <= scalars.count else { return false }
        for (offset, scalar) in wanted.enumerated() where scalars[index + offset] != scalar { return false }
        index += wanted.count
        return true
    }
    func count() -> Int? {
        var value = 0
        var digits = 0
        var overflow = false
        while index < scalars.count, scalars[index].value >= 48, scalars[index].value <= 57 {
            let digit = Int(scalars[index].value - 48)
            if !overflow {
                let (next, multiplied) = value.multipliedReportingOverflow(by: 10)
                let (sum, added) = next.addingReportingOverflow(digit)
                if multiplied || added { overflow = true } else { value = sum }
            }
            digits += 1
            index += 1
        }
        if digits == 0 { return nil }
        return overflow ? 1 : value
    }
    guard take("@@ -"), count() != nil else { return nil }
    var old = 1
    if index < scalars.count, scalars[index] == "," {
        index += 1
        guard let value = count() else { return nil }
        old = value
    }
    guard take(" +"), count() != nil else { return nil }
    var new = 1
    if index < scalars.count, scalars[index] == "," {
        index += 1
        guard let value = count() else { return nil }
        new = value
    }
    guard take(" @@") else { return nil }
    return (old, new)
}

/// Header-looking source lines inside a hunk still count as changes. Android `diffStats`.
private func changeDiffStats(_ diff: String) -> (additions: Int, deletions: Int) {
    var old = 0, new = 0, additions = 0, deletions = 0
    for line in changeLines(diff) {
        if let counts = changeHunkCounts(line) {
            old = counts.old; new = counts.new
        } else if old > 0 || new > 0 {
            switch line.first {
            case .some("+"): additions += 1; new -= 1
            case .some("-"): deletions += 1; old -= 1
            case .some(" "): old -= 1; new -= 1
            default: break
            }
        } else if line.hasPrefix("+") && !line.hasPrefix("+++") {
            additions += 1
        } else if line.hasPrefix("-") && !line.hasPrefix("---") {
            deletions += 1
        }
    }
    return (additions, deletions)
}

/// Codex sends an added/deleted file as its bare content; give it a hunk so it reads as all-added/all-removed lines.
/// Android `wholeFileDiff`.
private func wholeFileDiff(kind: String, diff: String) -> String {
    let sign: Character
    switch kind {
    case "add", "added": sign = "+"
    case "delete", "deleted": sign = "-"
    default: return diff
    }
    if diff.isEmpty || changeLines(diff).contains(where: { changeHunkCounts($0) != nil }) { return diff }
    let body = diff.hasSuffix("\n") ? String(diff.dropLast()) : diff
    let lines = body.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
    let header = sign == "+" ? "@@ -0,0 +1,\(lines.count) @@" : "@@ -1,\(lines.count) +0,0 @@"
    return ([header] + lines.map { "\(sign)\($0)" }).joined(separator: "\n")
}

/// Whether an item is the cumulative snapshot a turn's summary is read from: `turn/diff/updated` whose `params.diff`
/// is a primitive (Kotlin `is JsonPrimitive`, which includes JSON null). A JSON null snapshot then leaves no files,
/// and the recorded edits stay replaced, as on Android.
private func changeIsSnapshot(_ item: TimelineItem) -> Bool {
    guard item.kind == "turn/diff/updated", case .object(let params) = item.raw["params"], let diff = params["diff"] else { return false }
    if case .array = diff { return false }
    if case .object = diff { return false }
    return true
}
