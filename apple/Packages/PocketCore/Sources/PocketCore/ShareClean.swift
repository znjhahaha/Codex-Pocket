import Foundation

/// Android `ui/ShareMessages.kt` `shareClean`: text shared as a picture leaves out links' targets, local file paths,
/// identifiers and device tokens, so a screenshot of a conversation can be sent to someone else.
public enum ShareClean {
    private static let link = try! NSRegularExpression(pattern: #"!?\[([^\]\n]*)]\([^)]*\)"#)
    private static let path = try! NSRegularExpression(pattern: #"(?i)(?:[a-z]:[\\/]|\\\\|(?<![\p{L}\p{N}/])/(?!/)|~/)[^\s，。；`]+"#)
    private static let identifier = try! NSRegularExpression(pattern: #"(?i)\b[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}\b"#)
    private static let device = try! NSRegularExpression(pattern: #"(?im)(?:computerId|deviceId|device_id|设备标识)\s*[:=：]\s*\S+"#)
    private static let mark = "•••"

    public static func clean(_ text: String) -> String {
        func replace(_ expression: NSRegularExpression, _ template: String, _ source: String) -> String {
            expression.stringByReplacingMatches(in: source, range: NSRange(location: 0, length: (source as NSString).length), withTemplate: template)
        }
        var value = replace(link, "$1", text)
        value = replace(path, mark, value)
        value = replace(identifier, mark, value)
        return replace(device, mark, value)
    }
}
