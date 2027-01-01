import Foundation

/// What a problem report says about where it came from: versions and whether the computer is reachable.
/// No names, paths, addresses or conversation text. Port of Android `FeedbackSheet.kt`.
public enum FeedbackReport {
    public static let issues = "https://github.com/znjhahaha/Codex-Pocket/issues/new"

    /// One line per runtime, in the shape Android writes: `Runtime: desktop, Codex 0.172.0, Pocket 1.0.10, bridge 1.0.10, online`.
    public static func runtime(_ value: Runtime) -> String {
        let codex = value.raw["version"].string
        let helper = value.raw["helperVersion"].optionalString ?? ""
        let bridge = value.raw["bridgeVersion"].optionalString ?? ""
        return "Runtime: \(value.source), Codex \(codex.isEmpty ? "?" : codex), Pocket \(helper.isEmpty ? "?" : helper), bridge \(bridge.isEmpty ? "-" : bridge), \(value.online ? "online" : "offline")"
    }

    public static func text(app: String, code: String, build: String, system: String, device: String, locale: String,
                            paired: Bool, online: Bool, runtimes: [Runtime]) -> String {
        var lines = [
            "App: \(app) (\(code)), build \(build)",
            "iOS: \(system), \(device)",
            "Locale: \(locale)",
            paired ? (online ? "Computer: online" : "Computer: offline") : "Computer: not paired"
        ]
        lines.append(contentsOf: runtimes.map(runtime))
        return lines.joined(separator: "\n")
    }

    /// Percent-encodes everything but the unreserved characters, so the report survives the query string unchanged.
    public static func encode(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    public static func url(report: String) -> String {
        issues + "?body=" + encode("**What happened / 问题描述**\n\n\n**Steps to reproduce / 复现步骤**\n\n\n---\n```\n\(report)\n```\n")
    }
}
