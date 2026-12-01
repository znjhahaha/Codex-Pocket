import Foundation

public struct ReadingPosition: Codable, Equatable, Sendable {
    public var rowID: String?
    public var followsLatest: Bool
    public init(rowID: String? = nil, followsLatest: Bool = true) { self.rowID = rowID; self.followsLatest = followsLatest }
    public static func isNearLatest(contentHeight: Double, offset: Double, viewportHeight: Double, bottomInset: Double) -> Bool {
        contentHeight + bottomInset - offset - viewportHeight <= 60
    }
    public func restored(in rows: [String]) -> ReadingPosition {
        guard !followsLatest else { return ReadingPosition() }
        // If a rollback removed the saved row, preserve reading mode at the
        // earliest available row instead of unexpectedly jumping to a live tail.
        return ReadingPosition(rowID: rowID.flatMap { rows.contains($0) ? $0 : nil } ?? rows.first, followsLatest: false)
    }
}
