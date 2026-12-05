import XCTest
@testable import PocketCore

final class AssistantParityTests: XCTestCase {
    func testTaskCreationInterleavesWithMessagesAndOtherConversationIsExcluded() {
        var state = AssistantState()
        state.read(["conversationId": "c", "messages": [
            ["id": "u", "role": "User", "text": "do it", "at_ms": 10],
            ["id": "a", "role": "Assistant", "text": "working", "at_ms": 30]
        ], "tasks": [["id": "t", "conversationId": "c"], ["id": "other", "conversationId": "elsewhere"]],
        "jobs": [["taskId": "t", "createdAtMs": 20], ["taskId": "other", "createdAtMs": 1]]])
        XCTAssertEqual(AssistantTimeline.rows(state).map(\.id), ["message:u", "task:t", "message:a"])
    }
    func testCoordinatorResultIsNotDuplicatedAndActivityFollowsItsReply() {
        var state = AssistantState()
        state.read(["conversationId": "c", "messages": [["id": "native", "role": "Assistant", "text": "Done", "operationId": "op"]],
            "operations": [["id": "op", "conversationId": "c", "role": "Coordinator", "phase": "Completed", "result": "Done", "activity": [["id": "step", "label": "Read", "status": "completed", "startedAtMs": 1]]]],
            "events": [["id": "summary", "conversationId": "c", "operation_id": "op", "kind": "summary", "detail": "Done", "at_ms": 20]]])
        let rows = AssistantTimeline.rows(state)
        XCTAssertEqual(rows.map(\.id), ["message:native", "activity:op"])
        XCTAssertEqual(rows[0].atMs, 20)
    }
    func testLatePollDoesNotEraseLongerLiveReply() {
        var state = AssistantState()
        state.streamOperation = "op"; state.streamText = "A complete live reply"
        state.read(["conversationId": "c", "messages": [["id": "a", "role": "Assistant", "text": "A complete", "operationId": "op"]],
            "operations": [["id": "op", "conversationId": "c", "phase": "Running"]]])
        XCTAssertEqual(state.streamText, "A complete live reply")
        XCTAssertEqual(AssistantTimeline.rows(state).compactMap(\.message).first?.text, "A complete live reply")
    }
    func testUntimedRowsKeepSourceOrderWithoutInventingTime() {
        var state = AssistantState()
        state.read(["messages": [["id": "a", "role": "User", "text": "first"], ["id": "b", "role": "User", "text": "second"]]])
        XCTAssertEqual(AssistantTimeline.rows(state).map(\.id), ["message:a", "message:b"])
        XCTAssertTrue(AssistantTimeline.rows(state).allSatisfy { $0.atMs == nil })
    }
    func testSecretHistoricalAnswersAreRedactedBeforeCaching() throws {
        let item: JSON = ["arguments": ["questions": [["id": "q", "question": "Password", "isSecret": true]]],
            "contentItems": [["text": .string(#"{"answers":{"q":{"answers":["fixture-secret"]}}}"#)]]]
        var state = AssistantState(); state.read(["questionHistory": [["id": "h", "item": item]]])
        XCTAssertFalse(try state.raw.encoded().contains("fixture-secret"))
        XCTAssertEqual(AssistantQuestionHistory.questions(state.raw["questionHistory"].array[0]["item"]).first?.answer, "敏感回答已隐藏")
    }
    func testOnlyStandaloneDisplayDirectiveIsRemoved() {
        let directive = #"::browser-complete{title="Done"}"#
        let text = "hello\n\(directive)\n```\n\(directive)\n```\nquoted \(directive)"
        XCTAssertEqual(AssistantTimeline.displayText(text), "hello\n```\n\(directive)\n```\nquoted \(directive)")
    }
    func testAttachmentValidationUsesBytesAndBoundedUTF8() throws {
        let png = try AssistantAttachments.captured(Data([137,80,78,71,13,10,26,10]), name: "misleading.txt")
        XCTAssertEqual(png.input["mime"], "image/png")
        let text = try AssistantAttachments.captured(Data("你好".utf8), name: "notes.png")
        XCTAssertEqual(text.input["mime"], "text/plain")
        XCTAssertThrowsError(try AssistantAttachments.text(Data([0xff,0xfe])))
        XCTAssertThrowsError(try AssistantAttachments.text(Data([65,0,66])))
        XCTAssertThrowsError(try AssistantAttachments.text(Data(repeating: 65, count: 256 * 1024 + 1)))
        XCTAssertThrowsError(try AssistantAttachments.validate([png,png]))
        XCTAssertThrowsError(try AssistantAttachments.file(root: URL(fileURLWithPath: "/tmp"), id: "../outside"))
    }
    func testOldNoteDecodesAndIndependentTitleDoesNotRewriteBody() throws {
        let old = Data(#"{"id":7,"body":"Original body","created":0,"updated":1,"pinned":false,"done":false}"#.utf8)
        var note = try JSONDecoder().decode(StashNote.self, from: old)
        XCTAssertEqual(note.title, "Original body"); XCTAssertEqual(note.status, "collect")
        note.explicitTitle = "Separate title"; note.project = "/project"; note.status = "ready"
        let kept = try JSONDecoder().decode(StashNote.self, from: JSONEncoder().encode(note))
        XCTAssertEqual(kept.body, "Original body"); XCTAssertEqual(kept.title, "Separate title"); XCTAssertEqual(kept.status, "ready")
        XCTAssertEqual(StashText.handoff(kept, worktree: true), "[Stash #7] 请在一个新的 git worktree 里实施这条需求。完成后用一两句话说明做了什么。")
    }
    func testMergeKeepsOldestIdentityLeastProgressAndAllLinks() throws {
        var old = StashNote(id: 1, body: "First"); old.status = "doing"
        var next = StashNote(id: 2, body: "Second\n![pic](2/p.png)"); next.explicitTitle = "Title"; next.status = "ready"; next.pinned = true; next.project = "/p"
        next.links = [StashConversationLink(chat: "chat", title: "Work", project: "/p", last: "done")]
        let merged = try XCTUnwrap(StashMerge.merged([next,old]))
        XCTAssertEqual(merged.id,1); XCTAssertEqual(merged.status,"ready"); XCTAssertTrue(merged.pinned)
        XCTAssertEqual(merged.project,"/p"); XCTAssertEqual(merged.links?.count,1)
        XCTAssertEqual(merged.body,"First\n\n---\n\n## Title\n\nSecond\n![pic](2/p.png)")
    }
}
