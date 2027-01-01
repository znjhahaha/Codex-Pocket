import Foundation

/// How much of a reply that is still being written is on screen. Text reaches a phone in bursts: a relay holds a few
/// frames back and then hands over a paragraph, and drawn as it lands the reply stands still and then jumps. Here what
/// has arrived is let out at a speed that follows how much is waiting, so a burst reads as writing and a steady
/// stream is shown as it comes. Nothing is held back for long: whatever waits is out within about `horizon` seconds.
/// Port of Android `ui/StreamPace.kt`.
public struct StreamPace: Equatable, Sendable {
    private var shown: Double
    private var rate = 0.0

    /// Seconds in which whatever is waiting would be out at the present speed.
    public static let horizon = 0.32
    public static let finishHorizon = 0.14
    /// Characters a second, however little is waiting.
    public static let floor = 28.0
    private static let rise = 0.05
    private static let fall = 0.18
    /// A frame that came late does not let a second's worth out at once.
    private static let maxStep = 0.05

    public init(shown: Int = 0) { self.shown = Double(shown) }

    public var position: Int { Int(shown) }

    /// Starts over from `length` characters shown, for text that is not a continuation of what was there.
    public mutating func reset(length: Int) { shown = Double(length); rate = 0.0 }

    /// Moves on by `seconds` towards `target` characters and says how many are shown. `finishing` is a reply that
    /// has ended: what is left is let out faster, since nothing more will come to join it.
    @discardableResult
    public mutating func advance(target: Int, seconds: Double, finishing: Bool = false) -> Int {
        let waiting = Double(target) - shown
        if waiting <= 0 { shown = Double(target); rate = 0.0; return target }
        let step = min(max(seconds, 0), Self.maxStep)
        let wanted = max(waiting / (finishing ? Self.finishHorizon : Self.horizon), Self.floor)
        // Speeds up at once when a burst lands, and eases off rather than stopping dead as it is used up.
        let ease = wanted > rate ? Self.rise : Self.fall
        rate += (wanted - rate) * (1 - exp(-step / ease))
        shown = min(shown + rate * step, Double(target))
        return position
    }
}

public enum StreamText {
    /// The part of `text` that is on screen at `length` characters. Swift counts a character as one grapheme
    /// cluster, so a cut never lands inside an emoji or a combined sequence.
    public static func cut(_ text: String, _ length: Int) -> String {
        let count = text.count
        if length >= count { return text }
        if length <= 0 { return "" }
        return String(text.prefix(length))
    }
}

/// How far to move this frame towards an end `distance` points away, or nil to go there at once: with motion off,
/// when the end is not even laid out, or when it is further than a third of the screen (a page of history, a long
/// paste). Port of Android `TranscriptScrolling.kt`'s `transcriptFollowStep`.
public func transcriptFollowStep(distance: Double, viewport: Double, motion: Bool) -> Double? {
    if !motion || distance <= 0 || viewport <= 0 || distance > viewport / 3 { return nil }
    return max(distance * 0.34, min(distance, 3))
}
