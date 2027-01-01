import Foundation
import SwiftUI
import PocketCore

/// What the conversation tells its reader about their absence, kept for one conversation: when it was last in front of
/// the reader and what was on record then. It gives the absence to tell about when the conversation comes back in
/// front of them (Android `rememberConversationRecap`).
///
/// In front means the app is started and the conversation is open: a conversation the reader sits in is looked at all
/// along (`beat`), so nothing that happens meanwhile is ever an absence. `caughtUp` says the conversation has been read
/// from the computer again; an absence is closed a moment after, with nothing in it if nothing had happened.
///
/// Time is given to every call: nothing here reads the clock and nothing wakes by itself. What is written down is
/// written in the background, one write after the other, so a process that ends without warning loses no more than
/// `beatMilliseconds`.
@MainActor
final class ConversationRecapController: ObservableObject {
    /// How often a conversation in front of its reader says so: a process that ends without warning loses no more than this.
    static let beatMilliseconds: Int64 = 15_000
    /// How long a conversation has to have been read and still before an absence is closed: what a new connection replays has arrived by then.
    static let settleMilliseconds: Int64 = 1_500
    /// Where a record of one conversation is kept: the record's text, by the conversation's id (`ThreadKey.encoded`).
    static let bucket = "recap"
    /// Which conversations of a computer have a record: their ids, by the computer's id. Forget a computer by it.
    static let indexBucket = "recapIndex"

    /// The absence being told about, or nil when there is none.
    @Published private(set) var span: RecapSpan?
    /// What happened while the reader was away, or nil when there is nothing to tell.
    @Published private(set) var summary: RecapSummary?

    private let wait: @MainActor (Int64) async -> Void
    private var chat: ThreadKey?
    private var store: PocketStore?
    private var latest = Timeline()
    /// What was last on record, kept for a timeline that is momentarily empty (a conversation read from the computer again).
    private var knownSeen: RecapMark?
    private var front = false
    private var caughtUp = false
    private var session = 0
    private var settleTask: Task<Void, Never>?
    private var settleRequest: SettleRequest?
    private var counted: Counted?
    private var writes: Task<Void, Never>?

    /// `wait` is how the settle moment is waited out; tests hand one that returns at once.
    init(wait: @escaping @MainActor (Int64) async -> Void = { millis in try? await Task.sleep(for: .milliseconds(millis)) }) {
        self.wait = wait
    }

    /// Milliseconds since 1970 for `now` arguments.
    static func currentMilliseconds(_ date: Date = Date()) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }

    /// `chat` is in front of its reader again: the app started, or the conversation was opened. What was kept for it is
    /// read back and the absence to tell about, if any, is given. Await it before `update`.
    func open(chat: ThreadKey, timeline: Timeline, store: PocketStore?, now: Int64) async {
        if self.chat != chat {
            // Leaving one conversation for another writes the first one down while it is still the one held.
            if front { keep(now: now) }
            adopt(chat, store: store)
        }
        self.store = store
        latest = timeline
        guard !front else { refresh(); scheduleSettle(now: now); return }
        front = true
        let session = self.session
        var record: RecapRecord?
        if let store, let text = try? await store.get(String.self, bucket: Self.bucket, key: chat.encoded) { record = RecapRecord.read(text) }
        // Another conversation may have taken over while the record was read.
        guard session == self.session, self.chat == chat, front else { return }
        knownSeen = record?.seen ?? knownSeen
        span = ConversationRecaps.arrive(record: record, now: now)
        keep(now: now)
        refresh()
        scheduleSettle(now: now)
    }

    /// The conversation's timeline, or whether it has been read from the computer again, has changed. Call it whenever
    /// either does, with the time of the change.
    func update(timeline: Timeline, caughtUp: Bool, now: Int64) {
        latest = timeline
        self.caughtUp = caughtUp
        refresh()
        scheduleSettle(now: now)
    }

    /// A heartbeat while the conversation is in front of its reader: what is on record is written down.
    func beat(now: Int64) {
        guard front else { return }
        keep(now: now)
    }

    /// The app or the conversation is no longer in front of its reader: what is on record is written down now.
    func leave(now: Int64) {
        guard front else { return }
        keep(now: now)
        front = false
        cancelSettle()
    }

    /// The reader put the absence away: it is not told again.
    func dismiss(now: Int64) {
        span = nil
        cancelSettle()
        keep(now: now)
        refresh()
    }

    /// Forgets every record kept of a computer's conversations, as forgetting the computer does. Await it where the
    /// computer is forgotten.
    static func removeRecords(computerID: String, store: PocketStore?) async {
        guard let store else { return }
        var keys = (try? await store.get([String].self, bucket: indexBucket, key: computerID)) ?? []
        // A record made before the index was kept is still found through the conversations cached for the computer.
        if let chats = try? await store.get([Chat].self, bucket: "chats", key: computerID) {
            for chat in chats where !keys.contains(chat.id) { keys.append(chat.id) }
        }
        let prefix = ((try? JSON.array([.string(computerID)]).encoded()) ?? "[]").dropLast() + ","
        for key in keys where key.hasPrefix(prefix) { try? await store.remove(bucket: bucket, key: key) }
        try? await store.remove(bucket: indexBucket, key: computerID)
    }

    /// Waits for the settle in flight, if any. For tests and for a caller that wants the write to have happened.
    func settleFinished() async { await settleTask?.value }

    /// Waits for every write asked for so far to have happened. For tests.
    func writesFinished() async { await writes?.value }

    // MARK: - Inside

    private struct SettleRequest: Equatable { let chat: ThreadKey; let back: Int64 }

    /// What the counted summary was counted from: it is counted again when a row arrives or a turn ends, never for
    /// every character of a reply being written.
    private struct Counted: Equatable {
        let span: RecapSpan?
        let items: Int
        let active: String?
        let completed: Int
    }

    private func adopt(_ chat: ThreadKey, store: PocketStore?) {
        session &+= 1
        self.chat = chat
        self.store = store
        cancelSettle()
        span = nil
        summary = nil
        counted = nil
        knownSeen = nil
        front = false
        caughtUp = false
    }

    private func refresh() {
        let key = Counted(span: span, items: latest.items.count, active: latest.activeTurn, completed: latest.completedTurns.count)
        guard key != counted else { return }
        counted = key
        summary = span.flatMap { ConversationRecaps.summary(timeline: latest, span: $0) }
    }

    /// An absence still open is closed `settleMilliseconds` after the conversation has been read and still. It is
    /// asked for once per absence: asking again while it waits does not put the moment off.
    private func scheduleSettle(now: Int64) {
        let open = span?.until == nil ? span : nil
        guard let open, caughtUp, front, let chat else { cancelSettle(); return }
        let request = SettleRequest(chat: chat, back: open.back)
        guard settleRequest != request else { return }
        settleTask?.cancel()
        settleRequest = request
        let wait = self.wait
        let due = now + Self.settleMilliseconds
        settleTask = Task { @MainActor [weak self] in
            await wait(Self.settleMilliseconds)
            guard !Task.isCancelled, let self, self.settleRequest == request, self.chat == request.chat, self.front,
                  let span = self.span, span.until == nil, span.back == request.back else { return }
            self.settleTask = nil
            self.settleRequest = nil
            self.span = ConversationRecaps.settled(timeline: self.latest, span: span)
            self.refresh()
            self.keep(now: due)
        }
    }

    private func cancelSettle() {
        settleRequest = nil
        settleTask?.cancel()
        settleTask = nil
    }

    /// Writes what is on record now for the conversation held: what was last seen on record (the last mark, or the
    /// one kept before when the timeline is empty) and the absence being told about. Writes happen in order.
    private func keep(now: Int64) {
        let seen = ConversationRecaps.mark(timeline: latest) ?? knownSeen
        knownSeen = seen
        guard let chat, let store, let text = RecapRecord(at: now, seen: seen, span: span).text else { return }
        let key = chat.encoded, computer = chat.computer
        let previous = writes
        writes = Task { @MainActor in
            await previous?.value
            do {
                try await store.put(text, bucket: Self.bucket, key: key)
                await Self.remember(computer: computer, key: key, store: store)
            } catch {}
        }
    }

    private static func remember(computer: String, key: String, store: PocketStore) async {
        var keys = (try? await store.get([String].self, bucket: indexBucket, key: computer)) ?? []
        guard !keys.contains(key) else { return }
        keys.append(key)
        try? await store.put(keys, bucket: indexBucket, key: computer)
    }
}
