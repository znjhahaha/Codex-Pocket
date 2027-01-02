import Foundation

/// UserMessageParsing.kt: Codex desktop prefixes a user turn that carries attachments with a Markdown wrapper:
///
/// ```
/// # Files mentioned by the user:
///
/// ## name.png: C:\path\name.png
/// Image attachment: true
/// ...
/// ## My request:
/// the text the user typed
/// ```
///
/// The wrapper is model context, not the user's words. Pocket shows the request and the files separately.
public struct UserMessage: Equatable, Sendable {
    public var request: String
    public var files: [MentionedFile]

    public init(request: String, files: [MentionedFile]) {
        self.request = request; self.files = files
    }
}

public enum UserMessageParsing {
    private static let filesHeader = "# Files mentioned by the user:"
    private static let requestHeader = "## My request:"

    public static func parse(_ text: String) -> UserMessage {
        // Swift reads "\r\n" as one character, so line endings are folded before any search.
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let trimmed = String(normalized.drop(while: { $0.isWhitespace }))
        guard trimmed.hasPrefix(filesHeader) else { return UserMessage(request: text, files: []) }
        guard let requestRange = trimmed.range(of: "\n" + requestHeader, options: .backwards) else {
            return UserMessage(request: text, files: [])
        }
        let request = String(trimmed[requestRange.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "\n\r "))
        let bodyStart = trimmed.index(trimmed.startIndex, offsetBy: filesHeader.count)
        let body = String(trimmed[bodyStart..<requestRange.lowerBound])
        var files: [MentionedFile] = []
        for line in lines(body) {
            if line.hasPrefix("## ") {
                let body = String(line.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
                // "name: path". A Windows drive letter has its own colon, so split at the first ": ".
                let split = body.range(of: ": ")
                let name = split.map { String(body[..<$0.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines) } ?? body
                let path = split.map { String(body[$0.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                if !name.isEmpty { files.append(MentionedFile(name: name, path: path, image: false)) }
            } else if line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "image attachment: true", let last = files.last {
                files[files.count - 1] = MentionedFile(name: last.name, path: last.path, image: true)
            }
        }
        var seen = Set<String>()
        var distinct: [MentionedFile] = []
        for file in files {
            let key = file.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? file.name : file.path
            if seen.insert(key).inserted { distinct.append(file) }
        }
        return UserMessage(request: request, files: distinct)
    }

    /// Kotlin `lineSequence()`: lines end at \r\n, \r or \n.
    private static func lines(_ text: String) -> [String] {
        text.components(separatedBy: "\n")
    }
}
