import XCTest
import PocketCore
@testable import CodexPocket

final class ConversationPresentationTests: XCTestCase {
    func testSuccessfulTaskFoldsAndExpansionKeepsEverySummarySegmentExactlyOnce() {
        var timeline = Timeline()
        timeline.snapshot([task(status: "completed")])
        let folded = ConversationPresentation.rows(timeline)
        XCTAssertEqual(folded.count, 3)
        XCTAssertEqual(folded[1].processID, "process:task")
        XCTAssertEqual(folded[1].items.map(\.itemID), ["reason", "tool"])
        let open = ConversationPresentation.rows(timeline, expanded: ["process:task"])
        XCTAssertEqual(open.filter { $0.processID == nil }.flatMap(\.items).map(\.itemID), ["user", "reason", "tool", "answer"])
        XCTAssertEqual(open.filter { $0.processID == nil }.flatMap(\.items).filter { $0.kind == "reasoning" }.first?.text, "first\n\nsecond")
        XCTAssertEqual(ConversationPresentation.anchor(timeline.items[1].id, in: folded), "process:task")
        XCTAssertEqual(ConversationPresentation.anchor(timeline.items[1].id, in: open), timeline.items[1].id)
    }
    func testFailedInterruptedUnknownActiveAndBlockedTasksNeverFoldAsSuccess() {
        for status in ["failed", "interrupted", "inProgress", "unknown"] {
            var timeline = Timeline(); timeline.snapshot([task(status: status)])
            XCTAssertFalse(ConversationPresentation.rows(timeline).contains { $0.processID != nil }, status)
        }
        var timeline = Timeline(); timeline.snapshot([task(status: "completed")])
        XCTAssertFalse(ConversationPresentation.rows(timeline, blockedTurns: ["task"]).contains { $0.processID != nil })
        timeline.turns = [:]
        XCTAssertFalse(ConversationPresentation.rows(timeline).contains { $0.processID != nil })
    }
    func testLinkedTaskNeedsAllMetadataAndFinalFragmentsRemainOutsideProcess() {
        var parent = task(status: "completed")
        parent["items"] = .array(Array(parent["items"].array.prefix(3)))
        let child: JSON = ["id": "child", "rootTurnId": "task", "status": "completed", "items": [
            ["id": "first", "type": "agentMessage", "phase": "final_answer", "text": "A"],
            ["id": "second", "type": "agentMessage", "phase": "final_answer", "text": "B"]]]
        var timeline = Timeline(); timeline.snapshot([parent, child])
        XCTAssertEqual(ConversationPresentation.rows(timeline).suffix(2).flatMap(\.items).map(\.text), ["A", "B"])
        timeline.turns.removeValue(forKey: "task")
        XCTAssertFalse(ConversationPresentation.rows(timeline).contains { $0.processID != nil })
    }
    func testPendingAsyncQuestionOnlyClosesAfterAnActualAnswer() throws {
        var native = task(status: "completed")
        var items = native["items"].array
        items.insert(["id": "question", "type": "agentMessage", "delivery": "async", "status": "completed", "questions": [["title": "Which option?"]]], at: 2)
        native["items"] = .array(items)
        var timeline = Timeline(); timeline.snapshot([native])
        XCTAssertFalse(ConversationPresentation.rows(timeline).contains { $0.processID != nil })
        let id = try JSON.array(["request_user_input_async", "question", 0]).encoded()
        let answer: JSON = [["questionItemId": .string(id), "answer": "A"]]
        items.insert(["id": "response", "type": "userMessage", "content": [["type": "text", "text": .string("<send_user_message_question_reply>\n" + (try answer.encoded()) + "\n</send_user_message_question_reply>")]]], at: 3)
        native["items"] = .array(items); timeline.snapshot([native])
        XCTAssertTrue(ConversationPresentation.rows(timeline).contains { $0.processID != nil })
    }
    func testItemlessLinkedFailureAndNoncontiguousTasksDoNotFold() {
        var timeline = Timeline()
        timeline.snapshot([task(status: "completed"), ["id": "empty", "rootTurnId": "task", "status": "failed", "items": []]])
        XCTAssertFalse(ConversationPresentation.rows(timeline).contains { $0.processID != nil })
        timeline.snapshot([task(status: "completed")])
        timeline.items.insert(item("outside", "agentMessage", turn: "other"), at: 2)
        XCTAssertFalse(ConversationPresentation.rows(timeline).contains { $0.processID != nil })
    }
    private func task(status: String) -> JSON {
        ["id": "task", "status": .string(status), "items": [
            ["id": "user", "type": "userMessage", "content": [["type": "text", "text": "request"]]],
            ["id": "reason", "type": "reasoning", "summary": ["first", "second"]],
            ["id": "tool", "type": "commandExecution", "command": "check", "status": "completed"],
            ["id": "answer", "type": "agentMessage", "text": "done"]]]
    }
    func testActivitiesKeepTurnAndProseBoundariesAndAllOriginalIDs() {
        let items = [item("a", "userMessage"), item("b", "commandExecution"), item("c", "fileChange"), item("d", "agentMessage"), item("e", "mcpToolCall"), item("f", "commandExecution", turn: "next")]
        let rows = ConversationPresentation.rows(items)
        XCTAssertEqual(rows.map { $0.items.count }, [1, 2, 1, 1, 1])
        XCTAssertEqual(rows.flatMap(\.items).map(\.id), items.map(\.id))
        XCTAssertEqual(ConversationPresentation.anchor(items[2].id, in: rows), items[1].id)
    }
    func testReasoningAndApprovalAreNotSwallowedByActivityGroup() {
        var approval = item("approval", "mcpToolCall"); approval.raw["method"] = "item/commandExecution/requestApproval"
        let items = [item("a", "commandExecution"), item("b", "reasoning"), approval, item("c", "fileChange")]
        XCTAssertEqual(ConversationPresentation.rows(items).count, 4)
    }
    func testBrowserStepsUseOnlyTitleAndBrowserMetadataForArtwork() {
        var step = item("cua", "mcpToolCall")
        step.raw["server"] = "mcp__cua_repl"
        step.raw["arguments"] = ["title": "打开项目", "code": "private code"]
        XCTAssertEqual(ConversationPresentation.title(step), "打开项目")
        XCTAssertEqual(ConversationPresentation.icon(step), "Computer")
        step.raw["result"] = ["_meta": ["codex/browserUse": true]]
        XCTAssertEqual(ConversationPresentation.icon(step), "PointerFrame")
    }
    func testCompletionDirectiveIsRemovedWithoutRemovingAnswer() {
        XCTAssertEqual(ConversationPresentation.answer("完成\n::browser-complete{title=\"Done\"}\n"), "完成\n")
    }
    private func item(_ id: String, _ type: String, turn: String = "turn") -> TimelineItem {
        TimelineItem(turnID: turn, raw: ["id": .string(id), "type": .string(type)])
    }
}
