import Foundation

/// Port of Android `data/ReplySuggestions.kt`: what the assistant suggests the user might send next. It writes them
/// itself at the very end of a reply, one per `<reply_suggestion>` line; they are shown as chips apart from the reply.
/// Only a trailing run counts: the tag quoted in the middle of a reply or in code stays text.
public enum ReplySuggestions {
    public static let tag = "reply_suggestion"
    public static let max = 4
    public static let maxLength = 80

    private static let open = "<reply_suggestion>"
    private static let close = "</reply_suggestion>"
    /// A list marker some models put before each line.
    private static let marker = try! NSRegularExpression(pattern: #"^(?:[-*•]|\d+[.)])[ \t]*"#)
    // Some real replies emit literal \n between the final structured tags. Recognize those
    // separators in the complete suffix only; never unescape Markdown or suggestion text.
    private static let separator = #"(?:[ \t]*(?:\r?\n|\\r\\n|\\n))+[ \t]*"#
    private static let whole = #"(?:[-*•][ \t]*|\d+[.)][ \t]*)?<reply_suggestion>[^<\r\n]*</reply_suggestion>"#
    private static let completeTail = try! NSRegularExpression(pattern: #"\#(separator)\#(whole)(?:\#(separator)\#(whole))*[ \t]*(?:\#(separator))?\z"#)
    private static let suggestion = try! NSRegularExpression(pattern: #"<reply_suggestion>([^<]*)</reply_suggestion>"#)

    /// The reply without its trailing suggestions, including one still being streamed.
    public static func strip(_ text: String) -> String {
        guard let start = tailStart(text) else { return text }
        return trimEnd((text as NSString).substring(to: start))
    }

    /// The whole suggestions at the end of `text`: at most `max`, none longer than `maxLength`.
    public static func of(_ text: String) -> [String] {
        guard let start = tailStart(text) else { return [] }
        let ns = text as NSString
        let range = NSRange(location: start, length: ns.length - start)
        var result: [String] = []
        for match in suggestion.matches(in: text, range: range) {
            let inner = ns.substring(with: match.range(at: 1))
            for line in inner.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, trimmed.utf16.count <= maxLength { result.append(trimmed) }
            }
        }
        return Array(result.prefix(max))
    }

    /// Where the trailing suggestions begin, or nil. Walks back over complete
    /// `<tag>…</tag>` lines; the last line may also be an unfinished one (streaming).
    private static func tailStart(_ text: String) -> Int? {
        guard text.contains("<") else { return nil }
        let ns = text as NSString
        var starts: [Int] = []
        if let match = completeTail.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) { starts.append(match.range.location) }
        if let line = lineTailStart(text) { starts.append(line) }
        guard let start = starts.min(), isNotBlank(ns.substring(to: start)) else { return nil }
        // Use the same Markdown grammar as the renderer: this also protects unclosed fences
        // during streaming and lazy blockquote continuation lines, without rewriting the body.
        if protectedTail(text, start: start) { return nil }
        return start
    }

    private static func lineTailStart(_ text: String) -> Int? {
        guard text.contains("<") else { return nil }
        let ns = text as NSString
        var end = ns.length
        var start: Int?
        var last = true
        while end > 0 {
            var lineStart = 0
            var search = end - 1
            while search >= 0 {
                if ns.character(at: search) == 10 { lineStart = search + 1; break }
                search -= 1
            }
            let raw = ns.substring(with: NSRange(location: lineStart, length: end - lineStart))
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = marker.stringByReplacingMatches(in: line, range: NSRange(location: 0, length: (line as NSString).length), withTemplate: "")
            let hasShape = body.hasPrefix(open) && body.hasSuffix(close) && body.utf16.count >= open.utf16.count + close.utf16.count
            let inner = hasShape ? String(body.dropFirst(open.count).dropLast(close.count)) : ""
            let wholeLine = hasShape && !inner.contains("<")
            var partial = false
            if last, !body.isEmpty {
                if open.hasPrefix(body) { partial = true }
                else if body.hasPrefix(open) {
                    let rest = String(body.dropFirst(open.count))
                    if let lt = rest.firstIndex(of: "<") { partial = close.hasPrefix(String(rest[lt...])) } else { partial = true }
                }
            }
            if line.isEmpty && start != nil {
                // Blank lines between the suggestions are skipped.
            } else if wholeLine || partial {
                start = lineStart
            } else {
                break
            }
            if !line.isEmpty { last = false }
            end = Swift.max(0, lineStart - 1)
            if lineStart == 0 { break }
        }
        // Something must be said before them; a reply of suggestions only keeps its text.
        guard let start, isNotBlank(ns.substring(to: start)) else { return nil }
        return start
    }

    /// The line holding `start` is inside a fenced or indented code block or a block quote, as CommonMark reads
    /// the whole reply: an unclosed fence, an indented line after a blank line, or a quote (including a lazy
    /// continuation line) keeps the tag as text.
    private static func protectedTail(_ text: String, start: Int) -> Bool {
        let ns = text as NSString
        var lines: [(start: Int, length: Int)] = []
        var index = 0
        while index <= ns.length {
            var end = index
            while end < ns.length, ns.character(at: end) != 10, ns.character(at: end) != 13 { end += 1 }
            lines.append((index, end - index))
            if end >= ns.length { break }
            if ns.character(at: end) == 13, end + 1 < ns.length, ns.character(at: end + 1) == 10 { index = end + 2 } else { index = end + 1 }
        }
        guard let target = lines.lastIndex(where: { start >= $0.start && start <= $0.start + $0.length }) else { return false }
        enum Kind { case normal, code, quote }
        var kind = Kind.normal
        var fence: (character: Character, count: Int)?
        var indented = false
        var quoteParagraph = false
        var previousBlank = true
        for (number, line) in lines.enumerated() {
            let raw = ns.substring(with: NSRange(location: line.start, length: line.length))
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if let opened = fence {
                if let mark = fenceMark(trimmed), mark.character == opened.character, mark.count >= opened.count, mark.rest.isEmpty {
                    fence = nil
                }
                kind = .code; indented = false; quoteParagraph = false; previousBlank = false
                if number == target { return true }
                continue
            }
            if trimmed.isEmpty {
                kind = .normal; quoteParagraph = false; previousBlank = true
                if number == target { return false }
                continue
            }
            if let opened = fenceMark(trimmed) {
                fence = (opened.character, opened.count)
                kind = .code; indented = false; quoteParagraph = false; previousBlank = false
                if number == target { return true }
                continue
            }
            let leading = raw.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            if leading >= 4, previousBlank || indented {
                indented = true; kind = .code; quoteParagraph = false; previousBlank = false
                if number == target { return true }
                continue
            }
            indented = false
            if trimmed.hasPrefix(">") {
                kind = .quote; quoteParagraph = true; previousBlank = false
                if number == target { return true }
                continue
            }
            if quoteParagraph {
                kind = .quote; previousBlank = false
                if number == target { return true }
                continue
            }
            kind = .normal; quoteParagraph = false; previousBlank = false
            if number == target { return false }
        }
        return kind == .code || kind == .quote
    }

    private static func fenceMark(_ trimmed: String) -> (character: Character, count: Int, rest: String)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let count = trimmed.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        return (first, count, String(trimmed.dropFirst(count)).trimmingCharacters(in: .whitespaces))
    }

    private static func isNotBlank(_ text: String) -> Bool { text.contains { !$0.isWhitespace } }

    private static func trimEnd(_ text: String) -> String {
        var end = text.endIndex
        while end > text.startIndex {
            let before = text.index(before: end)
            guard text[before].isWhitespace else { break }
            end = before
        }
        return String(text[..<end])
    }
}
