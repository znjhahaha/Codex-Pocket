import Foundation

public struct MarkdownFormula: Equatable, Sendable {
    public let latex: String
    public let source: String
    public let display: Bool
    public let complete: Bool
    public init(latex: String, source: String, display: Bool, complete: Bool = true) {
        self.latex = latex; self.source = source; self.display = display; self.complete = complete
    }
}
public enum MarkdownInlinePart: Equatable, Sendable {
    case text(String)
    case math(MarkdownFormula)
    public var formula: MarkdownFormula? { if case .math(let value) = self { return value }; return nil }
}
public enum MarkdownMath {
    /// Runs before Markdown unescapes punctuation. Code spans and link destinations remain untouched.
    public static func inline(_ source: String) -> [MarkdownInlinePart] {
        let chars = Array(source)
        var result: [MarkdownInlinePart] = [], plain = "", i = 0
        func flush() { if !plain.isEmpty { result.append(.text(plain)); plain = "" } }
        func has(_ token: String, _ offset: Int) -> Bool {
            let token = Array(token)
            return offset + token.count <= chars.count && Array(chars[offset..<(offset + token.count)]) == token
        }
        func escaped(_ offset: Int) -> Bool {
            var p = offset - 1
            while p >= 0 && chars[p] == "\\" { p -= 1 }
            return (offset - p - 1) % 2 != 0
        }
        while i < chars.count {
            if chars[i] == "`" {
                var n = 1
                while i + n < chars.count && chars[i + n] == "`" { n += 1 }
                var end = i + n
                while end < chars.count {
                    if has(String(repeating: "`", count: n), end), (end + n == chars.count || chars[end + n] != "`") {
                        plain += String(chars[i..<(end + n)]); i = end + n; break
                    }
                    end += 1
                }
                if end < chars.count { continue }
                plain += String(repeating: "`", count: n); i += n; continue
            }
            // CommonMark handles the URL itself, including balanced parentheses and escaped punctuation.
            if has("](", i) {
                var end = i + 2, depth = 1
                while end < chars.count && depth > 0 {
                    if !escaped(end) { if chars[end] == "(" { depth += 1 }; if chars[end] == ")" { depth -= 1 } }
                    end += 1
                }
                plain += String(chars[i..<end]); i = end; continue
            }
            if chars[i] == "<", let end = chars[(i + 1)...].firstIndex(of: ">") {
                let inside = String(chars[(i + 1)..<end])
                if inside.range(of: #"^(?:[A-Za-z][A-Za-z0-9+.-]*:[^\s]*|[^\s<>]+@[^\s<>]+|/?[A-Za-z][A-Za-z0-9-]*(?:\s+[^<>]*)?/?)$"#, options: .regularExpression) != nil {
                    plain += String(chars[i...end]); i = end + 1; continue
                }
            }
            let opening = has("\\(", i) ? "\\(" : has("\\[", i) ? "\\[" : has("$$", i) ? "$$" : chars[i] == "$" ? "$" : ""
            if opening.isEmpty {
                if chars[i] == "\\" && i + 1 < chars.count { plain += String(chars[i...(i + 1)]); i += 2 }
                else { plain.append(chars[i]); i += 1 }
                continue
            }
            let closing = opening == "\\(" ? "\\)" : opening == "\\[" ? "\\]" : opening
            let start = i + opening.count
            if opening == "$", start < chars.count, chars[start].isNumber {
                var tail = start
                while tail < chars.count && (chars[tail].isNumber || chars[tail] == "." || chars[tail] == ",") { tail += 1 }
                if tail < chars.count && "；，。".contains(chars[tail]) { plain += opening; i += opening.count; continue }
            }
            var end = start, found = false
            while end < chars.count {
                if opening == "$" && (chars[start].isWhitespace || chars[end] == "\n") { break }
                if opening == "$" && chars[end] == "$" && !escaped(end) && end + 1 < chars.count && chars[end + 1].isNumber { break }
                if end > start && has(closing, end) && !escaped(end) &&
                    (opening != "$" || (!chars[end - 1].isWhitespace && (end + 1 == chars.count || (!chars[end + 1].isNumber && chars[end + 1] != "$")))) {
                    let latex = String(chars[start..<end])
                    if !latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        flush(); let stop = end + closing.count
                        result.append(.math(MarkdownFormula(latex: latex, source: String(chars[i..<stop]), display: opening == "$$" || opening == "\\[")))
                        i = stop; found = true
                    }
                    break
                }
                end += 1
            }
            if found { continue }
            if opening.hasPrefix("\\") {
                flush(); result.append(.math(MarkdownFormula(latex: String(chars[start...]), source: String(chars[i...]), display: opening == "\\[", complete: false))); i = chars.count
            } else { plain += opening; i += opening.count }
        }
        flush(); return result
    }
}
