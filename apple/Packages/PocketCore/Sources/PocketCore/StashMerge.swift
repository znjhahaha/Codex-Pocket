import Foundation

public enum StashMerge {
    public static func merged(_ notes: [StashNote], now: Date = Date()) -> StashNote? {
        let ordered = notes.sorted { $0.id < $1.id }
        guard var kept = ordered.first else { return nil }
        kept.body = ordered.map { note in
            let body = note.body.trimmingCharacters(in: .whitespacesAndNewlines)
            if note.id != kept.id, let title = note.explicitTitle, !title.isEmpty {
                return ["## " + title, body].filter { !$0.isEmpty }.joined(separator: "\n\n")
            }
            return body
        }.filter { !$0.isEmpty }.joined(separator: "\n\n---\n\n")
        let statuses = ["collect", "ready", "doing", "done"]
        kept.status = statuses[ordered.compactMap { statuses.firstIndex(of: $0.status) }.min() ?? 0]
        kept.pinned = ordered.contains { $0.pinned }
        kept.project = kept.project ?? ordered.compactMap(\.project).first
        var seen = Set<String>()
        kept.links = ordered.flatMap { $0.links ?? [] }.filter { seen.insert($0.chat).inserted }
        kept.updated = now
        return kept
    }
}
