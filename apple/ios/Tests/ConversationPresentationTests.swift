import XCTest
import PocketCore
@testable import CodexPocket

final class ConversationPresentationTests: XCTestCase {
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
