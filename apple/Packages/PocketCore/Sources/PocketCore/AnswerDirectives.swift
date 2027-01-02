import Foundation

/// A file attached by the user or cited by an answer.
public struct MentionedFile: Hashable, Sendable {
    public var name: String
    public var path: String
    public var image: Bool

    public init(name: String, path: String, image: Bool) {
        self.name = name; self.path = path; self.image = image
    }
}

/// `text` is the copyable answer. Only a reply with review cards needs a separate display structure.
public struct AnswerContent: Equatable, Sendable {
    public var text: String
    public var files: [MentionedFile]
    public var commentParts: [CodeCommentPart]?

    public init(text: String, files: [MentionedFile], commentParts: [CodeCommentPart]? = nil) {
        self.text = text; self.files = files; self.commentParts = commentParts
    }
}

/// AnswerDirectives.kt: the desktop renders `:codex-*{key="value"}` directives as chips or hides them. Markdown
/// would show them as raw text, so strip them outside code fences and keep cited files for chips.
public enum AnswerDirectives {
    // `::browser-complete{title="..."}` is what Codex ends a turn in the browser with; the desktop hides it too.
    private static let directive = try! NSRegularExpression(pattern: #":{1,3}codex-([a-z0-9-]+)\{([^}\n]*)\}|::browser-complete\{title="(?:\\.|[^"\\\n])*"\}"#)
    private static let browser = "::browser-complete{"
    private static let attribute = try! NSRegularExpression(pattern: #"([A-Za-z_][\w-]*)\s*=\s*"([^"]*)""#)
    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "svg", "heic"]

    public static func parse(_ text: String) -> AnswerContent {
        var files: [MentionedFile] = []
        var seen = Set<String>()
        let comments = CodeComments.split(text)
        guard let comments else { return AnswerContent(text: stripLegacy(text, files: &files, seen: &seen), files: files) }
        var parts: [CodeCommentPart] = []
        for part in comments {
            if case .prose(let prose) = part {
                let stripped = stripLegacy(prose, files: &files, seen: &seen)
                if !isBlank(stripped) { parts.append(.prose(stripped)) }
            } else {
                parts.append(part)
            }
        }
        return AnswerContent(text: CodeComments.copy(parts), files: files, commentParts: parts)
    }

    private static func stripLegacy(_ text: String, files: inout [MentionedFile], seen: inout Set<String>) -> String {
        if !text.contains("codex-") && !text.contains(browser) { return text }
        var fence: String?
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            let trimmed = String(line.drop(while: { $0.isWhitespace }))
            if let marker = fenceMarker(trimmed) {
                if fence == nil { fence = marker } else if let opened = fence, marker.hasPrefix(opened) { fence = nil }
                lines.append(line)
                continue
            }
            // A broken or still streaming review is text, including apparent directives inside its attributes.
            if fence != nil || trimmed.hasPrefix(CodeComments.prefix) || (!line.contains("codex-") && !line.contains(browser)) {
                lines.append(line)
                continue
            }
            var found = false
            let stripped = stripDirectives(line, files: &files, seen: &seen, found: &found)
            // A line that held only directives disappears instead of leaving a blank paragraph.
            if found && isBlank(stripped) { continue }
            lines.append(stripped)
        }
        // Extra blank lines left behind are harmless: Markdown folds them into one paragraph break.
        return trimNewlines(lines.joined(separator: "\n"))
    }

    private static func fenceMarker(_ trimmed: String) -> String? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let run = trimmed.prefix(while: { $0 == first })
        return run.count >= 3 ? String(run) : nil
    }

    private static func stripDirectives(_ line: String, files: inout [MentionedFile], seen: inout Set<String>, found: inout Bool) -> String {
        let ns = line as NSString
        let matches = directive.matches(in: line, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return line }
        var result = ""
        var cursor = 0
        for match in matches {
            result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            cursor = NSMaxRange(match.range)
            found = true
            let kind = match.range(at: 1).location == NSNotFound ? "" : ns.substring(with: match.range(at: 1))
            if kind == "file-citation" {
                let attrs = attributes(ns.substring(with: match.range(at: 2)))
                let path = (attrs["path"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !path.isEmpty, seen.insert(path).inserted {
                    let name = baseName(path)
                    files.append(MentionedFile(name: name, path: path, image: imageExtensions.contains(extensionOf(name))))
                }
            }
        }
        result += ns.substring(from: cursor)
        return result
    }

    private static func attributes(_ source: String) -> [String: String] {
        let ns = source as NSString
        var values: [String: String] = [:]
        for match in attribute.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            values[ns.substring(with: match.range(at: 1))] = ns.substring(with: match.range(at: 2))
        }
        return values
    }

    private static func baseName(_ path: String) -> String {
        var value = path.replacingOccurrences(of: "\\", with: "/")
        while value.hasSuffix("/") { value.removeLast() }
        if let slash = value.lastIndex(of: "/") { return String(value[value.index(after: slash)...]) }
        return value
    }

    private static func extensionOf(_ name: String) -> String {
        guard let dot = name.lastIndex(of: ".") else { return "" }
        return String(name[name.index(after: dot)...]).lowercased()
    }

    private static func isBlank(_ text: String) -> Bool {
        text.allSatisfy { $0.isWhitespace }
    }

    private static func trimNewlines(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
    }
}
