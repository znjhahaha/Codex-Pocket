import XCTest
@testable import PocketCore

/// Port of Android `TurnChangeSummaryTest.kt`: what a finished turn changed, from its native diff or its recorded edits.
final class TurnChangeSummaryTests: XCTestCase {
    private func edit(_ id: String, _ path: String = "a.rs", _ diff: String = "@@ -1 +1,2 @@\n-old\n+new\n+line",
                      status: String = "completed", kind: String = "update") -> TimelineItem {
        let change: JSON = ["path": .string(path), "kind": .string(kind), "diff": .string(diff)]
        return TimelineItem(turnID: "turn", raw: ["id": .string(id), "type": "fileChange", "status": .string(status), "changes": .array([change])], complete: true)
    }
    private func snapshot(_ id: String, _ text: String) -> TimelineItem {
        TimelineItem(turnID: "turn", raw: ["id": .string(id), "type": "turn/diff/updated", "params": ["diff": .string(text)]], complete: false)
    }
    private func timeline(_ items: TimelineItem...) -> Timeline {
        var result = Timeline()
        result.items = items
        result.completedTurns = ["turn"]
        return result
    }

    func testLatestCumulativeSnapshotReplacesEditsAndEarlierDiffs() throws {
        let value = timeline(edit("edit"), snapshot("first", "--- a/a.rs\n+++ b/a.rs\n@@ -0,0 +1,2 @@\n+a\n+b"),
            snapshot("last", "--- a/a.rs\n+++ b/a.rs\n@@ -0,0 +1 @@\n+a"))
        let summaries = turnChangeSummaries(value)
        XCTAssertEqual(summaries.count, 1)
        let summary = try XCTUnwrap(summaries.first)
        XCTAssertTrue(summary.cumulative); XCTAssertEqual(summary.files.count, 1)
        XCTAssertEqual(summary.additions, 1); XCTAssertEqual(summary.deletions, 0)
    }

    func testEmptyAuthoritativeDiffDoesNotReviveOldEdits() {
        XCTAssertTrue(turnChangeSummaries(timeline(edit("edit"), snapshot("last", ""))).isEmpty)
    }

    func testRecordedEditsDeduplicatePathsAndExcludeFailures() throws {
        let summaries = turnChangeSummaries(timeline(edit("one"), edit("two"), edit("failed", "b.rs", status: "failed")))
        XCTAssertEqual(summaries.count, 1)
        let result = try XCTUnwrap(summaries.first)
        XCTAssertFalse(result.cumulative); XCTAssertEqual(result.files.count, 1)
        XCTAssertEqual(result.additions, 4); XCTAssertEqual(result.deletions, 2)
    }

    func testActiveAndUnknownTurnsNeverClaimCompletion() {
        var active = timeline(edit("one"))
        active.activeTurn = "turn"
        XCTAssertTrue(turnChangeSummaries(active).isEmpty)
        var unknown = timeline(edit("one"))
        unknown.completedTurns = []
        XCTAssertTrue(turnChangeSummaries(unknown).isEmpty)
        var running = timeline(edit("one"))
        running.turns = ["turn": TimelineTurn([:], id: "turn", status: "inProgress")]
        XCTAssertTrue(turnChangeSummaries(running).isEmpty)
    }

    func testBinaryCountsRemainUnknownAndNativeRenameUsesDestination() throws {
        let binary = edit("one", "image.png", "Binary files a/image.png and b/image.png differ")
        var original = edit("rename")
        original.raw["changes"] = .array([.object(["path": .string("old.rs"), "diff": "",
            "kind": .object(["type": "update", "movePath": "new.rs"])])])
        let result = try XCTUnwrap(turnChangeSummaries(timeline(binary, original)).first)
        XCTAssertTrue(result.hasUnknownCounts); XCTAssertTrue(result.counted.isEmpty)
        XCTAssertEqual(result.files.map(\.path), ["image.png", "new.rs"])
    }

    func testSummaryAttachesOnlyAfterTheFinalVisibleRowAndReviewKeepsDiff() throws {
        let edit = edit("one")
        let answer = TimelineItem(turnID: "turn", raw: ["id": "answer", "type": "agentMessage", "text": "Done"], complete: true)
        let value = timeline(edit, answer)
        let rows = [RecapRow(id: edit.id, keys: [edit.id]), RecapRow(id: answer.id, keys: [answer.id])]
        let cards = changeSummaryRows(timeline: value, rows: rows)
        XCTAssertEqual(Set(cards.keys), [answer.id])
        let summaries = try XCTUnwrap(cards.values.first)
        XCTAssertEqual(summaries.count, 1)
        let summary = try XCTUnwrap(summaries.first)
        XCTAssertEqual(summary.files.map(\.diff), changedFiles(summary.review()).map(\.diff))
    }

    /// Android deduplicates by the path with `\` read as `/`, keeping the last record's path as written; the UI draws
    /// that path with `/` too. A turn whose `turns` entry is failed or interrupted is terminal without `completedTurns`.
    func testBackslashPathsDeduplicateAndTurnsStatusIsTerminal() throws {
        let merged = try XCTUnwrap(turnChangeSummaries(timeline(edit("one", "src\\a.rs"), edit("two", "src/a.rs"))).first)
        XCTAssertEqual(merged.files.count, 1)
        XCTAssertEqual(merged.files.first?.path, "src/a.rs")
        XCTAssertEqual(merged.additions, 4); XCTAssertEqual(merged.deletions, 2)

        let kept = try XCTUnwrap(turnChangeSummaries(timeline(edit("one", "src\\a.rs"))).first)
        XCTAssertEqual(kept.files.first?.path, "src\\a.rs")

        var failed = timeline(edit("one"))
        failed.completedTurns = []
        failed.turns = ["turn": TimelineTurn([:], id: "turn", status: "failed")]
        XCTAssertEqual(turnChangeSummaries(failed).count, 1)
        failed.turns = ["turn": TimelineTurn([:], id: "turn", status: "interrupted")]
        XCTAssertEqual(turnChangeSummaries(failed).count, 1)
        failed.turns = ["turn": TimelineTurn([:], id: "turn", status: "completed")]
        XCTAssertEqual(turnChangeSummaries(failed).count, 1)
    }

    /// Added and deleted files sent as bare content get a hunk, so their lines count and the detail reads as a diff.
    /// A single-file review carries just that file.
    func testAddedAndDeletedFilesSentAsContentGetAHunk() throws {
        let added = try XCTUnwrap(turnChangeSummaries(timeline(edit("add", "new.txt", "line1\nline2", kind: "add"))).first)
        XCTAssertEqual(added.files.first?.diff, "@@ -0,0 +1,2 @@\n+line1\n+line2")
        XCTAssertEqual(added.additions, 2); XCTAssertEqual(added.deletions, 0)
        XCTAssertFalse(added.hasUnknownCounts)
        XCTAssertEqual(added.counted.count, 1)

        let removed = try XCTUnwrap(turnChangeSummaries(timeline(edit("delete", "old.txt", "line1\nline2\n", kind: "delete"))).first)
        XCTAssertEqual(removed.files.first?.diff, "@@ -1,2 +0,0 @@\n-line1\n-line2")
        XCTAssertEqual(removed.additions, 0); XCTAssertEqual(removed.deletions, 2)

        let file = try XCTUnwrap(added.files.first)
        let single = changedFiles(added.review(file: file))
        XCTAssertEqual(single.count, 1)
        XCTAssertEqual(single.first?.diff, file.diff)
        XCTAssertEqual(single.first?.path, "new.txt")
        XCTAssertEqual(added.review().raw["changes"].array.count, 1)
        XCTAssertEqual(added.review().kind, "fileChange")
    }
}
