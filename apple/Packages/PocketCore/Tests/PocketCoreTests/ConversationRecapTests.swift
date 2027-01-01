import XCTest
@testable import PocketCore

/// What is counted of a conversation for the reader who was away, and when there is an absence to tell about at all.
final class ConversationRecapTests: XCTestCase {
    private let minute: Int64 = 60_000

    private func asked(_ turn: String, _ id: String, _ text: String = "继续") -> TimelineItem {
        TimelineItem(turnID: turn, raw: ["id": .string(id), "type": "userMessage", "content": [["type": "text", "text": .string(text)]]], complete: true)
    }
    private func said(_ turn: String, _ id: String, _ text: String = "好了", complete: Bool = true) -> TimelineItem {
        TimelineItem(turnID: turn, raw: ["id": .string(id), "type": "agentMessage", "text": .string(text)], complete: complete)
    }
    private func ran(_ turn: String, _ id: String, exit: Int? = 0, complete: Bool = true, stopped: Bool = false) -> TimelineItem {
        var raw: JSON = ["id": .string(id), "type": "commandExecution", "command": "npm test"]
        if let exit { raw["exitCode"] = .integer(Int64(exit)) }
        if stopped { raw["pocketStopped"] = true }
        return TimelineItem(turnID: turn, raw: raw, complete: complete)
    }
    private func edit(_ turn: String, _ id: String, _ paths: [String], status: String = "completed", complete: Bool = true) -> TimelineItem {
        TimelineItem(turnID: turn, raw: ["id": .string(id), "type": "fileChange", "status": .string(status),
                                         "changes": .array(paths.map { ["path": .string($0), "diff": "+a"] })], complete: complete)
    }
    private func timeline(_ items: [TimelineItem], active: String? = nil, ended: [String: String] = [:], began: [String: Int64] = [:]) -> Timeline {
        var result = Timeline()
        result.items = items
        result.activeTurn = active
        result.completedTurns = Set(ended.keys)
        var turns: [String: TimelineTurn] = [:]
        for id in Set(ended.keys).union(began.keys).union([active].compactMap { $0 }) {
            var turn = TimelineTurn([:], id: id, status: ended[id] ?? "inProgress")
            turn.startedAtMilliseconds = began[id]
            turns[id] = turn
        }
        result.turns = turns
        return result
    }
    private func away(_ from: Timeline, minutes: Int64 = 42, until: String? = nil) -> RecapSpan {
        RecapSpan(from: ConversationRecaps.mark(timeline: from)!, left: 1_000, back: 1_000 + minutes * minute, until: until)
    }
    private func renamed(_ item: TimelineItem, _ id: String) -> TimelineItem {
        var raw = item.raw; raw["id"] = .string(id)
        return TimelineItem(turnID: item.turnID, raw: raw, complete: item.complete)
    }

    private var seen: [TimelineItem] { [asked("t1", "u1"), ran("t1", "c1"), said("t1", "a1")] }
    private var left: Timeline { timeline(seen, ended: ["t1": "completed"]) }

    func testWhatIsOnRecordIsTheLastItemItsTurnAndItsPlaceInIt() {
        XCTAssertNil(ConversationRecaps.mark(timeline: Timeline()))
        XCTAssertEqual(ConversationRecaps.mark(timeline: left), RecapMark(item: seen[2].id, turn: "t1", place: 3, complete: true))
        let writing = timeline(seen + [asked("t2", "u2"), said("t2", "a2", complete: false)], active: "t2", ended: ["t1": "completed"])
        XCTAssertEqual(ConversationRecaps.mark(timeline: writing), RecapMark(item: said("t2", "a2").id, turn: "t2", place: 2, complete: false))
        // A message the phone has only just put there for its own send is not on record yet.
        var sending = asked("t2", "pending"); sending.raw["_pocketOptimistic"] = true
        XCTAssertEqual(ConversationRecaps.mark(timeline: timeline(seen + [sending]))?.item, seen[2].id)
    }

    func testAnAbsenceIsToldAboutOnlyAfterThreeMinutesAndNeverForAFirstLook() {
        let mark = ConversationRecaps.mark(timeline: left)
        XCTAssertNil(ConversationRecaps.arrive(record: nil, now: 10 * minute), "never looked at")
        XCTAssertNil(ConversationRecaps.arrive(record: RecapRecord(at: 0), now: 10 * minute), "looked at before anything was read")
        XCTAssertNil(ConversationRecaps.arrive(record: RecapRecord(at: 0, seen: mark), now: 3 * minute - 1), "a short absence")
        XCTAssertEqual(ConversationRecaps.arrive(record: RecapRecord(at: 0, seen: mark), now: 3 * minute), RecapSpan(from: mark!, left: 0, back: 3 * minute))
        // A clock put back is no absence.
        XCTAssertNil(ConversationRecaps.arrive(record: RecapRecord(at: 10 * minute, seen: mark), now: 0))
        // The reader who sits in the conversation is looked at all along: the record is seconds old whenever it is asked.
        XCTAssertNil(ConversationRecaps.arrive(record: RecapRecord(at: 60 * minute - 15_000, seen: mark), now: 60 * minute))
    }

    func testAnAbsenceNeitherReadNorPutAwayIsStillToldAndReachesToNowAfterAnotherOne() {
        let told = RecapSpan(from: ConversationRecaps.mark(timeline: left)!, left: 0, back: 5 * minute, until: "end")
        let later = ConversationRecaps.mark(timeline: timeline(seen + [asked("t2", "u2")]))
        // Back within moments: the same absence, closed where it was.
        XCTAssertEqual(ConversationRecaps.arrive(record: RecapRecord(at: 6 * minute, seen: later, span: told), now: 6 * minute + 20_000), told)
        // Away again: it begins where it began and is read to its end anew.
        XCTAssertEqual(ConversationRecaps.arrive(record: RecapRecord(at: 6 * minute, seen: later, span: told), now: 30 * minute),
                       RecapSpan(from: told.from, left: told.left, back: 30 * minute, until: nil))
        // Put away, the next absence begins at what was on record when the reader last left.
        XCTAssertEqual(ConversationRecaps.arrive(record: RecapRecord(at: 6 * minute, seen: later), now: 30 * minute),
                       RecapSpan(from: later!, left: 6 * minute, back: 30 * minute))
    }

    func testASpanAcrossSeveralTurnsCountsFilesOnceCommandsFailuresAndTurns() {
        let now = timeline(seen + [
            asked("t2", "u2"), edit("t2", "e1", ["src/a.kt", "src/b.kt"]), ran("t2", "c2"), ran("t2", "c3", exit: 2), said("t2", "a2"),
            asked("t3", "u3"), edit("t3", "e2", ["src\\a.kt", "README.md"]), ran("t3", "c4", exit: 1), ran("t3", "c5"), said("t3", "a3"),
        ], ended: ["t1": "completed", "t2": "completed", "t3": "completed"])
        let summary = ConversationRecaps.summary(timeline: now, span: away(left))!
        XCTAssertEqual(summary.awayMillis, 42 * minute)
        XCTAssertEqual(summary.files, ["src/a.kt", "src/b.kt", "README.md"])
        XCTAssertEqual(summary.commands, 4); XCTAssertEqual(summary.failed, 2)
        XCTAssertEqual(summary.turns, 2); XCTAssertEqual(summary.last, .finished)
        XCTAssertEqual(summary.unseen.first, asked("t2", "u2").id)
        XCTAssertEqual(summary.items, 10)
    }

    func testEditsRefusedOrUnfinishedAndCommandsStillRunningOrStoppedByTheReaderAreNotCounted() {
        let now = timeline(seen + [
            asked("t2", "u2"), edit("t2", "e1", ["kept.kt"]), edit("t2", "e2", ["refused.kt"], status: "declined"),
            edit("t2", "e3", ["half.kt"], complete: false), ran("t2", "c2", exit: nil, complete: false), ran("t2", "c3", exit: 137, stopped: true),
            said("t2", "a2"),
        ], ended: ["t1": "completed", "t2": "completed"])
        let summary = ConversationRecaps.summary(timeline: now, span: away(left))!
        XCTAssertEqual(summary.files, ["kept.kt"])
        XCTAssertEqual(summary.commands, 1, "a command that ended is counted, one still running is not")
        XCTAssertEqual(summary.failed, 0, "a terminal the reader stopped did not fail")
    }

    func testTheLastTurnIsSaidAsItStands() {
        func last(_ status: String?, active: String? = nil) -> RecapSummary {
            var ended = ["t1": "completed", "t2": "completed"]
            if let status { ended["t3"] = status }
            return ConversationRecaps.summary(timeline: timeline(seen + [asked("t2", "u2"), said("t2", "a2"), asked("t3", "u3"), ran("t3", "c3")],
                                                                 active: active, ended: ended), span: away(left))!
        }
        XCTAssertEqual(last(nil, active: "t3").turns, 1); XCTAssertEqual(last(nil, active: "t3").last, .running)
        XCTAssertEqual(last("failed").turns, 1); XCTAssertEqual(last("failed").last, .failed)
        XCTAssertEqual(last("interrupted").turns, 1); XCTAssertEqual(last("interrupted").last, .interrupted)
        XCTAssertEqual(last("completed").turns, 2); XCTAssertEqual(last("completed").last, .finished)
    }

    func testATurnLeftRunningIsTakenUpWhereItWasAndAnAnswerLeftHalfWrittenIsReadAgain() {
        let writing = timeline(seen + [asked("t2", "u2"), ran("t2", "c2"), said("t2", "a2", "正在", complete: false)], active: "t2", ended: ["t1": "completed"])
        let now = timeline(seen + [asked("t2", "u2"), ran("t2", "c2"), said("t2", "a2", "正在改，改完了"), ran("t2", "c3", exit: 1)],
                           ended: ["t1": "completed", "t2": "completed"])
        let summary = ConversationRecaps.summary(timeline: now, span: away(writing))!
        XCTAssertEqual(summary.unseen, [said("t2", "a2").id, ran("t2", "c3").id])
        XCTAssertEqual(summary.commands, 1); XCTAssertEqual(summary.failed, 1); XCTAssertEqual(summary.turns, 1)
        // Still being written and nothing else: nothing has come to an end, so there is nothing to tell yet.
        XCTAssertNil(ConversationRecaps.summary(timeline: writing, span: away(writing)))
    }

    func testNothingNewIsNothingToTell() {
        XCTAssertNil(ConversationRecaps.summary(timeline: left, span: away(left)))
        XCTAssertNil(ConversationRecaps.settled(timeline: left, span: away(left)))
        // A thought that left no row, or a reply of nothing but white space, is not something that happened.
        let thought = TimelineItem(turnID: "t2", raw: ["id": "r", "type": "reasoning", "summary": ["想了想"]], complete: true)
        XCTAssertNil(ConversationRecaps.summary(timeline: timeline(seen + [thought, said("t2", "blank", " ")]), span: away(left)))
    }

    func testOnceTheConversationHasBeenReadAgainWhatComesLaterIsNotPartOfTheAbsence() {
        let back = timeline(seen + [asked("t2", "u2"), ran("t2", "c2"), said("t2", "a2")], ended: ["t1": "completed", "t2": "completed"])
        let closed = ConversationRecaps.settled(timeline: back, span: away(left))!
        XCTAssertEqual(closed.until, said("t2", "a2").id)
        // The reader asks for more and watches it run: none of that is told as if they had been away for it.
        let watched = timeline(seen + [asked("t2", "u2"), ran("t2", "c2"), said("t2", "a2"), asked("t3", "u3"), ran("t3", "c3", exit: 1), edit("t3", "e", ["x.kt"])],
                               active: "t3", ended: ["t1": "completed", "t2": "completed"])
        let summary = ConversationRecaps.summary(timeline: watched, span: closed)!
        XCTAssertEqual(summary.commands, 1); XCTAssertEqual(summary.failed, 0); XCTAssertEqual(summary.files, [])
        XCTAssertEqual(summary.turns, 1); XCTAssertEqual(summary.last, .finished)
        // With nothing in it when it was closed, an absence is over: what is watched afterwards never opens it again.
        let nothing = ConversationRecaps.settled(timeline: left, span: away(left))
        XCTAssertNil(nothing.flatMap { ConversationRecaps.summary(timeline: watched, span: $0) })
    }

    func testAConversationReadAgainUnderOtherItemNamesIsTakenUpByTurnAndPlace() {
        // Read back from Codex's history, items are numbered by position; the turn and how far into it the reader was still hold.
        let again = timeline([renamed(seen[0], "item-1"), renamed(seen[1], "item-2"), renamed(seen[2], "item-3"),
                              renamed(asked("t2", "u2"), "item-4"), renamed(ran("t2", "c2", exit: 3), "item-5")],
                             ended: ["t1": "completed", "t2": "completed"])
        let summary = ConversationRecaps.summary(timeline: again, span: away(left))!
        XCTAssertEqual(summary.unseen, [renamed(asked("t2", "u2"), "item-4").id, renamed(ran("t2", "c2", exit: 3), "item-5").id])
        XCTAssertEqual(summary.failed, 1)
        // Left in the middle of a turn, the rest of that turn is what is new.
        let middle = timeline([seen[0], seen[1]], active: "t1")
        let rest = ConversationRecaps.summary(timeline: timeline([renamed(seen[0], "item-1"), renamed(seen[1], "item-2"), renamed(seen[2], "item-3")],
                                                                 ended: ["t1": "completed"]), span: away(middle))!
        XCTAssertEqual(rest.unseen, [renamed(seen[2], "item-3").id])
    }

    func testWhenTheTurnLeftAtIsNoLongerReadOnlyTurnsBegunSinceAreNew() {
        let newer = [asked("t8", "u8"), ran("t8", "c8"), said("t8", "a8")]
        let span = away(left)
        let since = timeline(newer, ended: ["t8": "completed"], began: ["t8": span.left + 5_000])
        XCTAssertEqual(ConversationRecaps.summary(timeline: since, span: span)!.items, 3)
        // Begun before the reader left, or with no time of its own: it cannot be said to be new, and nothing is told.
        XCTAssertNil(ConversationRecaps.summary(timeline: timeline(newer, ended: ["t8": "completed"], began: ["t8": span.left - 5_000]), span: span))
        XCTAssertNil(ConversationRecaps.summary(timeline: timeline(newer, ended: ["t8": "completed"]), span: span))
    }

    func testATurnThatKeptNoRecordOfItsEditsIsCountedByItsDiff() {
        let diff = TimelineItem(turnID: "t2", raw: ["id": "event:1", "type": "turn/diff/updated", "params": [
            "diff": "diff --git a/site/index.html b/site/index.html\n--- a/site/index.html\n+++ b/site/index.html\n@@ -1 +1 @@\n-a\n+b\n"]], complete: true)
        let now = timeline(seen + [asked("t2", "u2"), diff, said("t2", "a2")], ended: ["t1": "completed", "t2": "completed"])
        XCTAssertEqual(ConversationRecaps.summary(timeline: now, span: away(left))!.files, ["site/index.html"])
        // The diff is of the whole turn: for a turn the reader saw the beginning of, only the edits recorded since count.
        let begun = timeline(seen + [asked("t2", "u2")], active: "t2", ended: ["t1": "completed"])
        XCTAssertEqual(ConversationRecaps.summary(timeline: now, span: away(begun))!.files, [])
    }

    func testReadingIsTakenUpAtTheRowHoldingTheFirstItemNotSeen() {
        let now = timeline(seen + [asked("t2", "u2"), ran("t2", "c2"), said("t2", "a2")], ended: ["t1": "completed", "t2": "completed"])
        let summary = ConversationRecaps.summary(timeline: now, span: away(timeline(seen + [asked("t2", "u2")], active: "t2", ended: ["t1": "completed"])))!
        let command = ran("t2", "c2")
        // The first item not seen is inside the turn's fold: the fold is the place, shut.
        let folded = [RecapRow(id: asked("t2", "u2").id, keys: [asked("t2", "u2").id]),
                      RecapRow(id: "process:t2", keys: [command.id, said("t2", "a2").id], folded: true)]
        XCTAssertEqual(ConversationRecaps.row(rows: folded, summary: summary), "process:t2")
        // Open, the row inside it is.
        let opened = folded + [RecapRow(id: "activity:" + command.id, keys: [command.id])]
        XCTAssertEqual(ConversationRecaps.row(rows: opened, summary: summary), "activity:" + command.id)
        XCTAssertNil(ConversationRecaps.row(rows: seen.map { RecapRow(id: $0.id, keys: [$0.id]) }, summary: summary))
    }

    func testWhatIsKeptIsReadBackAsItWasWritten() {
        let record = RecapRecord(at: 5 * minute, seen: ConversationRecaps.mark(timeline: left),
                                 span: RecapSpan(from: RecapMark(item: "[\"t0\",\"x\"]", turn: "t0", place: 2, complete: false), left: 1, back: 2, until: "[\"t1\",\"a1\"]"))
        XCTAssertEqual(RecapRecord.read(record.text!), record)
        XCTAssertEqual(RecapRecord.read(RecapRecord(at: 7).text!), RecapRecord(at: 7))
        XCTAssertNil(RecapRecord.read("not json"))
    }

    // MARK: - What is shown and what changed

    func testWhatTheTranscriptShowsAndWhatIsOnlyAMarkerForThePhone() {
        let message = asked("t1", "u1")
        XCTAssertTrue(ConversationRecaps.recapVisible(message))
        var injected = said("t1", "a1"); injected.raw["pocketContextSource"] = "runtime-environment"
        XCTAssertFalse(ConversationRecaps.recapVisible(injected))
        XCTAssertFalse(ConversationRecaps.recapVisible(TimelineItem(turnID: "t1", raw: ["id": "h", "type": "hook/prompt"])))
        XCTAssertFalse(ConversationRecaps.recapVisible(TimelineItem(turnID: "t1", raw: ["id": "h", "type": "mcpToolCall", "method": "HookStarted"])))
        XCTAssertTrue(ConversationRecaps.recapVisible(TimelineItem(turnID: "t1", raw: ["id": "h", "type": "mcpToolCall", "method": "tools/call"])))
    }

    func testAReplyWithNothingToShowIsNotCounted() {
        XCTAssertTrue(ConversationRecaps.silent(said("t1", "a1", " ")))
        XCTAssertFalse(ConversationRecaps.silent(said("t1", "a1", "好了")))
        XCTAssertFalse(ConversationRecaps.silent(asked("t1", "u1", "")))
        var asked_ = said("t1", "a1", ""); asked_.raw["questions"] = [["id": "q"]]
        XCTAssertFalse(ConversationRecaps.silent(asked_))
        var picture = said("t1", "a1", ""); picture.raw["content"] = [["type": "image", "mediaId": "m"]]
        XCTAssertFalse(ConversationRecaps.silent(picture))
        var text = said("t1", "a1", ""); text.raw["content"] = [["type": "text", "text": ""]]
        XCTAssertTrue(ConversationRecaps.silent(text))
    }

    func testACommandTheReaderStoppedIsKnownByItsMark() {
        XCTAssertTrue(ConversationRecaps.stoppedByReader(ran("t1", "c1", exit: 137, stopped: true)))
        XCTAssertFalse(ConversationRecaps.stoppedByReader(ran("t1", "c1", exit: 137)))
        var marked = said("t1", "a1"); marked.raw["pocketStopped"] = true
        XCTAssertFalse(ConversationRecaps.stoppedByReader(marked))
    }

    func testTheFilesOfATurnAreReadFromItsChangesOrItsDiff() {
        XCTAssertEqual(ConversationRecaps.activityFiles(edit("t1", "e1", ["a.kt", "b.kt"])), ["a.kt", "b.kt"])
        XCTAssertEqual(ConversationRecaps.activityFiles(said("t1", "a1")), [])
        // A diff without git headers: each file begins where a pair of --- and +++ lines follows the last hunk.
        let plain = """
        --- a/old.txt
        +++ b/new.txt
        @@ -1,2 +1,2 @@
        -a
        +b
         c
        --- a/gone.txt
        +++ /dev/null
        @@ -1 +0,0 @@
        -x
        """
        XCTAssertEqual(ConversationRecaps.activityFiles(TimelineItem(turnID: "t1", raw: ["id": "d", "type": "turn/diff/updated", "params": ["diff": .string(plain)]])),
                       ["new.txt", "gone.txt"])
        // Git headers, tabs after the path and Windows line endings.
        let git = "diff --git a/src/A.swift b/src/A.swift\r\n--- a/src/A.swift\t2024-01-01\r\n+++ b/src/A.swift\t2024-01-02\r\n@@ -1 +1 @@\r\n-a\r\n+b\r\n" +
            "diff --git a/src/B.swift b/src/B.swift\r\nnew file mode 100644\r\n--- /dev/null\r\n+++ b/src/B.swift\r\n@@ -0,0 +1 @@\r\n+x\r\n"
        XCTAssertEqual(ConversationRecaps.activityFiles(TimelineItem(turnID: "t1", raw: ["id": "d", "type": "turn/diff/updated", "params": ["diff": .string(git)]])),
                       ["src/A.swift", "src/B.swift"])
        // A hunk header without a count means one line of that side.
        let one = "--- a/one.txt\n+++ b/one.txt\n@@ -1 +1 @@\n-a\n+b\n"
        XCTAssertEqual(ConversationRecaps.activityFiles(TimelineItem(turnID: "t1", raw: ["id": "d", "type": "turn/diff/updated", "params": ["diff": .string(one)]])),
                       ["one.txt"])
    }
}

/// How an absence is put into words: how long it was, and a line for each kind of thing that happened.
final class ConversationRecapWordsTests: XCTestCase {
    private let minute: Int64 = 60_000
    private func summary(files: Int = 0, commands: Int = 0, failed: Int = 0, turns: Int = 0, last: RecapTurn? = nil, items: Int = 1) -> RecapSummary {
        RecapSummary(awayMillis: 42 * minute, files: (0..<files).map { "f\($0)" }, commands: commands, failed: failed, turns: turns, last: last, items: items, unseen: ["k"])
    }

    func testAnAbsenceIsSaidInItsTwoLargestUnits() {
        XCTAssertEqual(recapAway(3 * minute), "3 分钟")
        XCTAssertEqual(recapAway(42 * minute + 59_000), "42 分钟")
        XCTAssertEqual(recapAway(60 * minute), "1 小时")
        XCTAssertEqual(recapAway(125 * minute), "2 小时 5 分钟")
        XCTAssertEqual(recapAway(24 * 60 * minute + 10 * minute), "1 天")
        XCTAssertEqual(recapAway((3 * 24 + 4) * 60 * minute + 30 * minute), "3 天 4 小时")
    }

    func testEachKindOfThingHasItsLineAndAKindThereWasNoneOfIsNotSaid() {
        XCTAssertEqual(recapLines(summary: summary(files: 7, commands: 12, failed: 1, turns: 2, last: .running), waiting: 1),
                       ["运行了 12 条命令，1 条失败", "完成 2 轮，最后一轮仍在进行", "有 1 件事等你处理"])
        XCTAssertEqual(recapLines(summary: summary(commands: 3, turns: 1, last: .finished), waiting: 0), ["运行了 3 条命令", "完成 1 轮"])
        XCTAssertEqual(recapLines(summary: summary(turns: 1, last: .failed), waiting: 0), ["完成 1 轮，最后一轮失败"])
        XCTAssertEqual(recapLines(summary: summary(turns: 2, last: .interrupted), waiting: 0), ["完成 2 轮，最后一轮已中断"])
        XCTAssertEqual(recapLines(summary: summary(last: .running), waiting: 0), ["这一轮仍在进行"])
        XCTAssertEqual(recapLines(summary: summary(last: .failed), waiting: 0), ["这一轮失败了"])
        XCTAssertEqual(recapLines(summary: summary(last: .interrupted), waiting: 0), ["这一轮已中断"])
        // Files have a line of their own, opened to their paths; with nothing else to say the new rows are counted.
        XCTAssertEqual(recapLines(summary: summary(files: 2), waiting: 0), [])
        XCTAssertEqual(recapLines(summary: summary(items: 3), waiting: 0), ["新增 3 条记录"])
    }
}
