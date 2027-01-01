import XCTest
@testable import PocketCore
@testable import CodexPocket

/// What the open conversation tells its reader about their absence, and what it writes down for the next time it comes back.
final class ConversationRecapControllerTests: XCTestCase {
    private let minute: Int64 = 60_000

    private func chat(_ thread: String = "t", computer: String = "c1") -> ThreadKey {
        ThreadKey(computer: computer, store: "s", thread: thread)
    }
    private func asked(_ turn: String, _ id: String) -> TimelineItem {
        TimelineItem(turnID: turn, raw: ["id": .string(id), "type": "userMessage", "content": [["type": "text", "text": "继续"]]], complete: true)
    }
    private func said(_ turn: String, _ id: String) -> TimelineItem {
        TimelineItem(turnID: turn, raw: ["id": .string(id), "type": "agentMessage", "text": "好了"], complete: true)
    }
    private func timeline(_ items: [TimelineItem], active: String? = nil, ended: [String: String] = [:]) -> Timeline {
        var result = Timeline()
        result.items = items
        result.activeTurn = active
        result.completedTurns = Set(ended.keys)
        var turns: [String: TimelineTurn] = [:]
        for id in Set(ended.keys).union([active].compactMap { $0 }) {
            turns[id] = TimelineTurn([:], id: id, status: ended[id] ?? "inProgress")
        }
        result.turns = turns
        return result
    }
    /// A controller whose settle moment passes at once, and a store of its own.
    @MainActor private func fixture() throws -> (ConversationRecapController, PocketStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PocketStore(root: root)
        addTeardownBlock { try await store.close(); try FileManager.default.removeItem(at: root) }
        return (ConversationRecapController(wait: { _ in }), store)
    }
    private var first: Timeline { timeline([asked("t1", "u1"), said("t1", "a1")], ended: ["t1": "completed"]) }
    private var back: Timeline {
        timeline([asked("t1", "u1"), said("t1", "a1"), asked("t2", "u2"), said("t2", "a2")], ended: ["t1": "completed", "t2": "completed"])
    }

    @MainActor func testAFirstLookTellsNothingAndAnAbsenceIsToldWhenTheConversationComesBack() async throws {
        let (controller, store) = try fixture()
        let key = chat()
        await controller.open(chat: key, timeline: first, store: store, now: 1_000)
        XCTAssertNil(controller.span); XCTAssertNil(controller.summary)
        await controller.leave(now: 1_000 + 10 * minute)
        await controller.writesFinished()
        await controller.open(chat: key, timeline: back, store: store, now: 1_000 + 42 * minute)
        XCTAssertEqual(controller.span, RecapSpan(from: RecapMark(item: said("t1", "a1").id, turn: "t1", place: 2, complete: true),
                                                  left: 1_000 + 10 * minute, back: 1_000 + 42 * minute))
        XCTAssertEqual(controller.summary?.awayMillis, 32 * minute)
        XCTAssertEqual(controller.summary?.unseen, [asked("t2", "u2").id, said("t2", "a2").id])
        XCTAssertEqual(controller.summary?.turns, 1); XCTAssertEqual(controller.summary?.last, .finished)
    }

    @MainActor func testAShortAbsenceIsNotToldAbout() async throws {
        let (controller, store) = try fixture()
        let key = chat()
        await controller.open(chat: key, timeline: first, store: store, now: 0)
        await controller.leave(now: 10 * minute)
        await controller.writesFinished()
        await controller.open(chat: key, timeline: back, store: store, now: 12 * minute)
        XCTAssertNil(controller.span); XCTAssertNil(controller.summary)
    }

    @MainActor func testABeatKeepsTheRecordFreshSoSittingInTheConversationIsNoAbsence() async throws {
        // Without a beat, the record is as old as the look that wrote it: an hour later the absence is told.
        let (told, store) = try fixture()
        let key = chat()
        await told.open(chat: key, timeline: first, store: store, now: 0)
        await told.writesFinished()
        let old = ConversationRecapController(wait: { _ in })
        await old.open(chat: key, timeline: first, store: store, now: 60 * minute)
        XCTAssertEqual(old.span, RecapSpan(from: RecapMark(item: said("t1", "a1").id, turn: "t1", place: 2, complete: true), left: 0, back: 60 * minute))
        // With a beat a moment before the process ended, the record is seconds old and nothing is told.
        let (kept, other) = try fixture()
        await kept.open(chat: key, timeline: first, store: other, now: 0)
        kept.beat(now: 60 * minute - 15_000)
        await kept.writesFinished()
        let fresh = ConversationRecapController(wait: { _ in })
        await fresh.open(chat: key, timeline: first, store: other, now: 60 * minute)
        XCTAssertNil(fresh.span)
    }

    @MainActor func testPutAwayTheAbsenceIsNotToldAgainAndTheNextBeginsAtWhatWasOnRecordThen() async throws {
        let (controller, store) = try fixture()
        let key = chat()
        await controller.open(chat: key, timeline: first, store: store, now: 0)
        await controller.leave(now: 10 * minute)
        await controller.writesFinished()
        await controller.open(chat: key, timeline: back, store: store, now: 30 * minute)
        XCTAssertNotNil(controller.span); XCTAssertNotNil(controller.summary)
        controller.dismiss(now: 30 * minute + 5_000)
        XCTAssertNil(controller.span); XCTAssertNil(controller.summary)
        await controller.writesFinished()
        let next = ConversationRecapController(wait: { _ in })
        await next.open(chat: key, timeline: back, store: store, now: 40 * minute)
        XCTAssertEqual(next.span, RecapSpan(from: RecapMark(item: said("t2", "a2").id, turn: "t2", place: 2, complete: true),
                                            left: 30 * minute + 5_000, back: 40 * minute))
        XCTAssertNil(next.summary, "nothing came after what was on record when the reader put the absence away")
    }

    @MainActor func testAnAbsenceIsClosedAMomentAfterTheConversationIsReadAgainAndWhatComesLaterIsNotPartOfIt() async throws {
        let (controller, store) = try fixture()
        let key = chat()
        await controller.open(chat: key, timeline: first, store: store, now: 0)
        await controller.leave(now: 10 * minute)
        await controller.writesFinished()
        await controller.open(chat: key, timeline: back, store: store, now: 30 * minute)
        XCTAssertEqual(controller.span?.until, nil)
        // Read from the computer again and still: the absence closes a moment after.
        controller.update(timeline: back, caughtUp: true, now: 30 * minute + 1_000)
        await controller.settleFinished()
        await controller.writesFinished()
        XCTAssertEqual(controller.span?.until, said("t2", "a2").id)
        // What is watched afterwards is not part of the absence.
        let watched = timeline(back.items + [asked("t3", "u3")], active: "t3", ended: ["t1": "completed", "t2": "completed"])
        controller.update(timeline: watched, caughtUp: true, now: 32 * minute)
        XCTAssertEqual(controller.summary?.unseen, [asked("t2", "u2").id, said("t2", "a2").id])
        // The closed absence is kept: the next look within moments tells the same one, to the same end.
        let again = ConversationRecapController(wait: { _ in })
        await again.open(chat: key, timeline: back, store: store, now: 32 * minute)
        XCTAssertEqual(again.span?.until, said("t2", "a2").id)
        XCTAssertEqual(again.span?.from, controller.span?.from)
    }

    @MainActor func testAnAbsenceWithNothingInItIsOverOnceTheConversationIsReadAgain() async throws {
        let (controller, store) = try fixture()
        let key = chat()
        await controller.open(chat: key, timeline: first, store: store, now: 0)
        await controller.leave(now: 10 * minute)
        await controller.writesFinished()
        await controller.open(chat: key, timeline: first, store: store, now: 30 * minute)
        XCTAssertNotNil(controller.span); XCTAssertNil(controller.summary)
        controller.update(timeline: first, caughtUp: true, now: 30 * minute)
        await controller.settleFinished()
        XCTAssertNil(controller.span)
    }

    @MainActor func testForgettingAComputerForgetsItsRecordsAndLeavesOtherComputers() async throws {
        let (controller, store) = try fixture()
        let one = chat("a", computer: "c1"), two = chat("b", computer: "c1"), other = chat("x", computer: "c2")
        for key in [one, two, other] {
            await controller.open(chat: key, timeline: first, store: store, now: 0)
            await controller.leave(now: 5 * minute)
        }
        await controller.writesFinished()
        await ConversationRecapController.removeRecords(computerID: "c1", store: store)
        let kept = try await store.get(String.self, bucket: ConversationRecapController.bucket, key: other.encoded)
        XCTAssertNotNil(kept)
        let gone = try await store.get(String.self, bucket: ConversationRecapController.bucket, key: one.encoded)
        XCTAssertNil(gone)
        let alsoGone = try await store.get(String.self, bucket: ConversationRecapController.bucket, key: two.encoded)
        XCTAssertNil(alsoGone)
        let index = try await store.get([String].self, bucket: ConversationRecapController.indexBucket, key: "c1")
        XCTAssertNil(index)
        let otherIndex = try await store.get([String].self, bucket: ConversationRecapController.indexBucket, key: "c2")
        XCTAssertEqual(otherIndex, [other.encoded])
    }
}
