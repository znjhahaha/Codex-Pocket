import Foundation

/// Android `data/MessageTimestamp.kt`: when a message was sent, read from its own persisted native timestamp.
public struct MessageTimestamp: Equatable, Sendable {
    public var epochMillis: Int64
    public var fromTurnStart: Bool

    public init(epochMillis: Int64, fromTurnStart: Bool = false) {
        self.epochMillis = epochMillis; self.fromTurnStart = fromTurnStart
    }
}

/// Persisted native timestamps only; never reuse last-sync, chat updatedAt, or observation clocks.
public func messageTimestamp(_ item: TimelineItem, _ timeline: Timeline?) -> MessageTimestamp? {
    func positiveMillis(_ value: JSON, millis: Bool = false) -> Int64? {
        func number(_ raw: Int64) -> Int64? {
            guard raw > 0 else { return nil }
            let result: Int64
            if millis || raw >= 100_000_000_000 { result = raw }
            else {
                guard raw <= Int64.max / 1_000 else { return nil }
                result = raw * 1_000
            }
            return result < 32_503_680_000_000 ? result : nil
        }
        switch value {
        case .integer(let raw): return number(raw)
        case .unsigned(let raw): return raw <= UInt64(Int64.max) ? number(Int64(raw)) : nil
        case .number(let raw):
            guard raw.isFinite, raw == raw.rounded(), raw >= -9.2e18, raw <= 9.2e18 else { return nil }
            return number(Int64(raw))
        case .string(let text):
            if let raw = Int64(text) { return number(raw) }
            if let date = isoInstant(text) {
                let millis = Int64((date.timeIntervalSince1970 * 1000).rounded())
                return millis > 0 ? millis : nil
            }
            return nil
        case .bool, .null, .array, .object: return nil
        }
    }
    for field in ["sentAtMs", "createdAtMs", "sentAt", "createdAt", "timestamp"] {
        if let millis = positiveMillis(item.raw[field], millis: field.hasSuffix("Ms")) { return MessageTimestamp(epochMillis: millis) }
    }
    // Native userMessage uses item.startedAtMs for both the initiating input and mid-turn
    // inserts. It is per-message data, distinct from turn.startedAtMs and local observation.
    if item.kind == "userMessage" {
        if let millis = positiveMillis(item.raw["startedAtMs"], millis: true) { return MessageTimestamp(epochMillis: millis) }
    }
    // Only the initiating user message can use its native turn's start. Never assign that
    // time to later inserted messages, whose own timestamps may not be available.
    guard item.kind == "userMessage", let timeline else { return nil }
    let first = timeline.items.first { $0.turnID == item.turnID }
    guard first?.id == item.id else { return nil }
    guard let start = timeline.turns[item.turnID]?.startedAtMilliseconds, start > 0 else { return nil }
    return MessageTimestamp(epochMillis: start, fromTurnStart: true)
}

/// `Instant.parse`: an ISO-8601 instant, with or without fractional seconds.
private func isoInstant(_ text: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: text) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: text)
}
