import Foundation

public enum MarkdownBlock: Equatable, Sendable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case quote(String)
    case code(language: String, text: String)
    case list(marker: String, text: String, depth: Int, checked: Bool?)
    case table(headers: [String], rows: [[String]], alignment: [Int])
    case image(label: String, url: String)
    case math(MarkdownFormula)
    case rule
}

public enum MarkdownDocument {
    public static func cells(_ line: String) -> [String] {
        var value = line.trimmingCharacters(in: .whitespaces)
        if value.first == "|" { value.removeFirst() }
        if value.last == "|", !value.hasSuffix("\\|") { value.removeLast() }
        var cells: [String] = [], cell = "", escaped = false, code = false
        for character in value {
            if escaped {
                if character != "|" { cell.append("\\") }
                cell.append(character); escaped = false; continue
            }
            if character == "\\" { escaped = true; continue }
            if character == "`" { code.toggle(); cell.append(character); continue }
            if character == "|", !code { cells.append(cell.trimmingCharacters(in: .whitespaces)); cell = "" }
            else { cell.append(character) }
        }
        if escaped { cell.append("\\") }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        return cells
    }

    public static func parse(_ source: String) -> [MarkdownBlock] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = [], paragraph: [String] = [], index = 0
        func flush() { if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph.removeAll() } }
        func fence(_ line: String) -> (Character, Int, String)? {
            let value = line.trimmingCharacters(in: .whitespaces)
            guard let first = value.first, first == "`" || first == "~" else { return nil }
            let count = value.prefix(while: { $0 == first }).count
            guard count >= 3 else { return nil }
            return (first, count, String(value.dropFirst(count)).trimmingCharacters(in: .whitespaces))
        }
        while index < lines.count {
            let line = lines[index], trimmed = line.trimmingCharacters(in: .whitespaces)
            if let (character, count, language) = fence(line) {
                flush(); index += 1; var code: [String] = [], closed = false
                while index < lines.count {
                    if let (endCharacter, endCount, suffix) = fence(lines[index]), endCharacter == character, endCount >= count, suffix.isEmpty { closed = true; index += 1; break }
                    code.append(lines[index]); index += 1
                }
                let content = code.joined(separator: "\n")
                if language == "math" {
                    blocks.append(.math(MarkdownFormula(latex: content, source: line + "\n" + content + (closed ? "\n" + String(repeating: character, count: count) : ""), display: true, complete: closed)))
                } else { blocks.append(.code(language: language.isEmpty ? "code" : language, text: content)) }
                continue
            }
            if trimmed.isEmpty { flush(); index += 1; continue }
            let opening = trimmed.hasPrefix("\\[") ? "\\[" : trimmed.hasPrefix("$$") && !trimmed.hasPrefix("$$$") ? "$$" : ""
            if !opening.isEmpty {
                let closing = opening == "\\[" ? "\\]" : "$$"
                let first = String(trimmed.dropFirst(opening.count))
                // A same-line formula followed by prose belongs to the inline parser.
                if first.range(of: closing) == nil || first.hasSuffix(closing) {
                    flush(); var raw = [line], body: [String] = [], part = first, complete = false
                    while true {
                        if part.trimmingCharacters(in: .whitespaces).hasSuffix(closing) {
                            body.append(String(part.trimmingCharacters(in: .whitespaces).dropLast(closing.count)))
                            complete = true; index += 1; break
                        }
                        body.append(part); index += 1
                        if index >= lines.count { break }
                        part = lines[index]; raw.append(part)
                    }
                    blocks.append(.math(MarkdownFormula(latex: body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
                        source: raw.joined(separator: "\n"), display: true, complete: complete))); continue
                }
            }
            let hashes = trimmed.prefix(while: { $0 == "#" }).count
            if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
                flush(); blocks.append(.heading(level: hashes, text: String(trimmed.dropFirst(hashes + 1)))); index += 1; continue
            }
            if ["---", "***", "___"].contains(trimmed.replacingOccurrences(of: " ", with: "")) { flush(); blocks.append(.rule); index += 1; continue }
            if trimmed.hasPrefix(">") {
                flush(); var quote: [String] = []
                while index < lines.count {
                    let next = lines[index].trimmingCharacters(in: .whitespaces)
                    guard next.hasPrefix(">") else { break }
                    let remainder = next.dropFirst(); quote.append(String(remainder.first == " " ? remainder.dropFirst() : remainder)); index += 1
                }
                blocks.append(.quote(quote.joined(separator: "\n"))); continue
            }
            if index + 1 < lines.count, line.contains("|") {
                let separators = cells(lines[index + 1]), headers = cells(line)
                if separators.count == headers.count, separators.allSatisfy({ $0.range(of: #"^:?-{3,}:?$"#, options: .regularExpression) != nil }) {
                    flush(); index += 2; var rows: [[String]] = []
                    while index < lines.count, lines[index].contains("|"), !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                        let row = cells(lines[index]); rows.append(Array((row + Array(repeating: "", count: headers.count)).prefix(headers.count))); index += 1
                    }
                    let alignment = separators.map { $0.hasSuffix(":") ? ($0.hasPrefix(":") ? 0 : 1) : -1 }
                    blocks.append(.table(headers: headers, rows: rows, alignment: alignment)); continue
                }
            }
            if let marker = trimmed.range(of: #"^(?:[-+*]|[0-9]+[.)])\s+"#, options: .regularExpression) {
                flush(); let rawMarker = String(trimmed[marker]).trimmingCharacters(in: .whitespaces)
                var body = String(trimmed[marker.upperBound...]); var checked: Bool?
                if body.hasPrefix("[ ] ") { checked = false; body = String(body.dropFirst(4)) }
                else if body.hasPrefix("[x] ") || body.hasPrefix("[X] ") { checked = true; body = String(body.dropFirst(4)) }
                blocks.append(.list(marker: rawMarker, text: body, depth: (line.count - trimmed.count) / 2, checked: checked)); index += 1; continue
            }
            if trimmed.hasPrefix("!["), let separator = trimmed.range(of: "]("), trimmed.hasSuffix(")") {
                let label = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<separator.lowerBound])
                let url = String(trimmed[separator.upperBound...].dropLast())
                flush(); blocks.append(.image(label: label, url: url)); index += 1; continue
            }
            paragraph.append(line); index += 1
        }
        flush(); return blocks
    }
}
