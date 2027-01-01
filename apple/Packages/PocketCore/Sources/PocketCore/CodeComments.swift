import Foundation

/// CodeComments.kt: review comments a desktop agent writes as standalone `::code-comment{...}` lines, and the prose
/// around them.
public struct CodeComment: Codable, Hashable, Sendable {
    public var title: String
    public var body: String
    public var file: String
    public var start: Int?
    public var end: Int?
    public var priority: Int?

    public init(title: String, body: String, file: String, start: Int? = nil, end: Int? = nil, priority: Int? = nil) {
        self.title = title; self.body = body; self.file = file; self.start = start; self.end = end; self.priority = priority
    }

    public var lines: String? {
        guard let start else { return nil }
        if let end, end != start { return "\(start)–\(end)" }
        return "\(start)"
    }

    public var copyText: String {
        var text = ""
        if let priority { text += "[P\(priority)] " }
        text += title + "\n" + file
        if let lines { text += ":" + lines }
        text += "\n" + body
        return text
    }
}

public enum CodeCommentPart: Hashable, Sendable {
    case prose(String)
    case group([CodeComment])
}

/// Desktop review comments are standalone lines, not a search-and-replace over Markdown prose.
public enum CodeComments {
    public static let prefix = "::code-comment{"
    private static let candidatePattern = #"(?m)^ {0,3}::code-comment\{[^\r\n]*"#
    private static let priorityPattern = #"^\[P([0-3])][ \t]*"#
    private static let fenceRunPattern = #"^( {0,3})(`{3,}|~{3,})(.*)$"#
    private static let listPattern = #"^( {0,3})([-+*]|[0-9]{1,9}[.)])([ \t]*)(.*)$"#
    private static let thematicPattern = #"^ {0,3}((\*[ \t]*){3,}|(-[ \t]*){3,}|(_[ \t]*){3,})$"#
    private static let headingPattern = #"^ {0,3}#{1,6}([ \t]|$)"#
    private static let setextPattern = #"^ {0,3}(=+|-+)[ \t]*$"#
    private static let quotePattern = #"^ {0,3}>"#

    public static func split(_ source: String) -> [CodeCommentPart]? {
        guard source.contains(prefix), let regex = try? NSRegularExpression(pattern: candidatePattern) else { return nil }
        let ns = source as NSString
        var candidates: [(Range<String.Index>, CodeComment)] = []
        for match in regex.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            guard let range = Range(match.range, in: source) else { continue }
            let line = String(source[range]).trimmingCharacters(in: .whitespaces)
            guard let comment = parseLine(line) else { continue }
            candidates.append((range, comment))
        }
        if candidates.isEmpty { return nil }

        // Classify candidate lines with Markdown itself. A token inside an inline span
        // (even across lines), fence, quote, or indented code is not top-level prose.
        var token = "\u{E000}pocket-review"
        while source.contains(token) { token += "_" }
        var marked = ""
        var at = source.startIndex
        for (index, candidate) in candidates.enumerated() {
            marked += source[at..<candidate.0.lowerBound]
            marked += token + String(index) + "\u{E001}"
            at = candidate.0.upperBound
        }
        marked += source[at...]

        let visible = visibleTokens(marked, token: token)
        if visible.isEmpty { return nil }

        var parts: [CodeCommentPart] = []
        var group: [CodeComment] = []
        var end = source.startIndex
        func flushGroup() {
            if !group.isEmpty {
                parts.append(.group(group))
                group = []
            }
        }
        for (index, candidate) in candidates.enumerated() where visible.contains(index) {
            let prose = String(source[end..<candidate.0.lowerBound])
            if !prose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                flushGroup()
                parts.append(.prose(prose))
            }
            group.append(candidate.1)
            end = candidate.0.upperBound
        }
        flushGroup()
        let rest = String(source[end...])
        if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(.prose(rest)) }
        return parts
    }

    public static func copy(_ source: String) -> String {
        guard let parts = split(source) else { return source }
        return copy(parts)
    }

    public static func copy(_ parts: [CodeCommentPart]) -> String {
        parts.map { part -> String in
            switch part {
            case .prose(let text): return trimNewlines(text)
            case .group(let comments): return comments.map(\.copyText).joined(separator: "\n\n")
            }
        }.joined(separator: "\n\n")
    }

    /// Keep the basename unless more of the path is needed to tell two files apart.
    public static func fileLabels(_ comments: [CodeComment]) -> [String] {
        let paths: [[String]] = comments.map { $0.file.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init) }
        var byName: [String: [[String]]] = [:]
        var seen = Set<[String]>()
        for path in paths where seen.insert(path).inserted {
            byName[path.last ?? "", default: []].append(path)
        }
        return paths.map { path in
            guard !path.isEmpty else { return "" }
            let peers = byName[path.last ?? ""] ?? []
            var count = path.count
            for n in 1...path.count where peers.filter({ Array($0.suffix(n)) == Array(path.suffix(n)) }).count == 1 {
                count = n
                break
            }
            return path.suffix(count).joined(separator: "/")
        }
    }

    // MARK: - One line

    static func parseLine(_ line: String) -> CodeComment? {
        let chars = Array(line)
        var at = prefix.count
        func spaces() { while at < chars.count && (chars[at] == " " || chars[at] == "\t") { at += 1 } }
        func take(_ c: Character) -> Bool {
            if at < chars.count && chars[at] == c { at += 1; return true }
            return false
        }
        func digits() -> String {
            let begin = at
            while at < chars.count && chars[at].isASCII && chars[at].isNumber { at += 1 }
            return String(chars[begin..<at])
        }
        func quoted(path: Bool) -> String? {
            var value = ""
            while at < chars.count {
                let c = chars[at]
                at += 1
                if c == "\"" { return value }
                if c != "\\" { value.append(c); continue }
                guard at < chars.count else { return nil }
                let next = chars[at]
                at += 1
                switch next {
                case "\"", "\\": value.append(next)
                case "n", "r", "t":
                    if path { value.append("\\"); value.append(next) }
                    else { value.append(next == "n" ? "\n" : next == "r" ? "\r" : "\t") }
                default: value.append("\\"); value.append(next)
                }
            }
            return nil
        }
        var fields: [String: String] = [:]
        spaces()
        while !take("}") {
            let begin = at
            while at < chars.count && chars[at].isASCII && chars[at].isLowercase { at += 1 }
            let key = String(chars[begin..<at])
            let numeric = key == "start" || key == "end" || key == "priority"
            if (!numeric && !["title", "body", "file"].contains(key)) || fields[key] != nil { return nil }
            spaces()
            if !take("=") { return nil }
            spaces()
            if take("\"") {
                guard let value = quoted(path: key == "file") else { return nil }
                fields[key] = value
            } else if numeric {
                let value = digits()
                if value.isEmpty { return nil }
                fields[key] = value
            } else {
                return nil
            }
            let next: Character? = at < chars.count ? chars[at] : nil
            if next != "}" && next != " " && next != "\t" { return nil }
            spaces()
        }
        spaces()
        if at != chars.count { return nil }
        guard let rawTitle = fields["title"]?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTitle.isEmpty else { return nil }
        guard let rawBody = fields["body"], !rawBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let body = rawBody.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard let rawFile = fields["file"] else { return nil }
        let file = rawFile.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !file.isEmpty, let last = file.last, last != "/" && last != "\\" else { return nil }
        if file.unicodeScalars.contains(where: { $0.value <= 0x1F || ($0.value >= 0x7F && $0.value <= 0x9F) }) { return nil }
        let prefixMatch = (try? NSRegularExpression(pattern: priorityPattern))?.firstMatch(in: rawTitle, range: NSRange(location: 0, length: (rawTitle as NSString).length))
        let title: String
        if let prefixMatch, let boundary = Range(NSRange(location: NSMaxRange(prefixMatch.range), length: 0), in: rawTitle) {
            title = String(rawTitle[boundary.lowerBound...])
        } else {
            title = rawTitle
        }
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        var start: Int?
        if let rawStart = fields["start"] {
            guard let value = Int32(rawStart), value > 0 else { return nil }
            start = Int(value)
        }
        var end: Int?
        if let rawEnd = fields["end"] {
            guard let value = Int32(rawEnd), let begin = start, Int(value) >= begin else { return nil }
            end = Int(value)
        }
        var priority: Int?
        if let rawPriority = fields["priority"] {
            guard let value = Int32(rawPriority), (0...3).contains(Int(value)) else { return nil }
            priority = Int(value)
        } else if let prefixMatch {
            priority = Int((rawTitle as NSString).substring(with: prefixMatch.range(at: 1)))
        }
        return CodeComment(title: title, body: body, file: file, start: start, end: end, priority: priority)
    }

    // MARK: - Which lines are top-level prose

    private static func trimNewlines(_ text: String) -> String {
        var value = Substring(text)
        while let first = value.first, first == "\r" || first == "\n" { value = value.dropFirst() }
        while let last = value.last, last == "\r" || last == "\n" { value = value.dropLast() }
        return String(value)
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    private static func tokenIndex(_ line: String, token: String) -> Int? {
        guard line.hasPrefix(token), line.hasSuffix("\u{E001}") else { return nil }
        let middle = line.dropFirst(token.count).dropLast()
        guard !middle.isEmpty, middle.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(middle)
    }

    /// Where code spans stand in `text`: a run of backticks is closed by the next run of exactly the same length.
    private static func codeSpans(_ text: String) -> [NSRange] {
        guard let regex = try? NSRegularExpression(pattern: "`+") else { return [] }
        let runs = regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).map(\.range)
        var spans: [NSRange] = []
        var i = 0
        while i < runs.count {
            let open = runs[i]
            var close = -1
            var j = i + 1
            while j < runs.count {
                if runs[j].length == open.length { close = j; break }
                j += 1
            }
            if close >= 0 {
                let end = NSMaxRange(runs[close])
                spans.append(NSRange(location: open.location, length: end - open.location))
                i = close + 1
            } else {
                i += 1
            }
        }
        return spans
    }

    private static func fenceRun(_ row: String) -> (ch: Character, count: Int, rest: String)? {
        guard let regex = try? NSRegularExpression(pattern: fenceRunPattern) else { return nil }
        let ns = row as NSString
        guard let match = regex.firstMatch(in: row, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let run = ns.substring(with: match.range(at: 2))
        guard let ch = run.first else { return nil }
        return (ch, run.count, ns.substring(with: match.range(at: 3)))
    }

    private static func listContentIndent(_ row: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: listPattern) else { return nil }
        let ns = row as NSString
        guard let match = regex.firstMatch(in: row, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let leading = match.range(at: 1).length, marker = match.range(at: 2).length, spaces = match.range(at: 3).length
        let rest = ns.substring(with: match.range(at: 4))
        if spaces == 0 && !rest.isEmpty { return nil }
        if rest.isEmpty { return leading + marker + 1 }
        return leading + marker + (spaces >= 5 ? 1 : max(spaces, 1))
    }

    private static func leadingSpaces(_ row: String) -> Int {
        var count = 0
        for c in row {
            if c == " " { count += 1 } else if c == "\t" { count += 4 - (count % 4) } else { break }
        }
        return count
    }

    private static func visibleTokens(_ marked: String, token: String) -> Set<Int> {
        let rows = marked.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var visible = Set<Int>()
        var fence: (ch: Character, count: Int)?
        var paragraph: [String] = []
        /// nil at top level; -1 in a block quote; else the content indent of a list item.
        var container: Int?
        var blankPending = false

        func flush() {
            guard !paragraph.isEmpty else { return }
            let text = paragraph.joined(separator: "\n")
            let spans = codeSpans(text)
            var offset = 0
            for line in paragraph {
                let length = line.utf16.count
                if let index = tokenIndex(line, token: token) {
                    let range = NSRange(location: offset, length: length)
                    if !spans.contains(where: { range.location >= $0.location && NSMaxRange(range) <= NSMaxRange($0) }) { visible.insert(index) }
                }
                offset += length + 1
            }
            paragraph.removeAll()
        }

        for row in rows {
            if let opened = fence {
                if let run = fenceRun(row), run.ch == opened.ch, run.count >= opened.count, run.rest.trimmingCharacters(in: .whitespaces).isEmpty { fence = nil }
                continue
            }
            if let run = fenceRun(row), !(run.ch == "`" && run.rest.contains("`")) {
                flush()
                container = nil
                blankPending = false
                fence = (run.ch, run.count)
                continue
            }
            if row.trimmingCharacters(in: .whitespaces).isEmpty {
                flush()
                blankPending = true
                continue
            }
            if blankPending {
                blankPending = false
                if let current = container, current >= 0, leadingSpaces(row) >= current {
                    // still inside the list item
                } else {
                    container = nil
                }
            }
            if tokenIndex(row, token: token) != nil {
                if container == nil { paragraph.append(row) }
                continue
            }
            if container == nil, !paragraph.isEmpty, matches(setextPattern, row) {
                paragraph.removeAll()
                continue
            }
            if matches(quotePattern, row) {
                flush()
                container = -1
                continue
            }
            if let indent = listContentIndent(row) {
                flush()
                container = indent
                continue
            }
            if matches(thematicPattern, row) {
                flush()
                container = nil
                continue
            }
            if matches(headingPattern, row) {
                flush()
                container = nil
                continue
            }
            if container != nil { continue }
            paragraph.append(row)
        }
        flush()
        return visible
    }
}
