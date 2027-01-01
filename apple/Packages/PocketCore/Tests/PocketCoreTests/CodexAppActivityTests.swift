import XCTest
@testable import PocketCore

/// Port of the Android Up Next cases (`CodexAppActivityUiTest`, `NativeActivityPresentation` label/state).
final class CodexAppActivityTests: XCTestCase {
    private func call(_ id: String, tool: String, namespace: String = "codex_app", arguments: JSON = [:], status: String? = nil, complete: Bool = true) -> TimelineItem {
        var raw: JSON = ["id": .string(id), "type": "mcpToolCall", "server": .string(namespace), "tool": .string(tool), "arguments": arguments]
        if let status { raw["status"] = .string(status) }
        return TimelineItem(turnID: "t", raw: raw, complete: complete)
    }

    func testUpNextStatusIsShownVerbatimWhileRunningOrCompleted() {
        let running = call("u1", tool: "update_up_next", arguments: ["status": "  Check the CI run  "], status: "inProgress", complete: false)
        let label = CodexAppActivity.label(running)
        XCTAssertEqual(label?.text, "Check the CI run")
        XCTAssertEqual(label?.icon, "UpNext")
        XCTAssertEqual(label?.verbatim, true)
        XCTAssertEqual(CodexAppActivity.state(running), .running)
        let done = call("u2", tool: "mcp__codex_app__update_up_next", namespace: "functions", arguments: ["status": "Check the CI run"], status: "completed")
        XCTAssertEqual(CodexAppActivity.label(done)?.text, "Check the CI run")
        XCTAssertEqual(CodexAppActivity.label(done)?.verbatim, true)
    }

    func testAClearedOrFailedUpNextFallsBackToItsActionName() {
        let cleared = call("u3", tool: "update_up_next", arguments: ["status": "   "], status: "completed")
        XCTAssertEqual(CodexAppActivity.label(cleared), CodexAppActivity.Label(text: "已更新下一步", icon: "UpNext"))
        let failed = call("u4", tool: "update_up_next", arguments: ["status": "Check the CI run"], status: "failed")
        XCTAssertEqual(CodexAppActivity.label(failed)?.text, "更新下一步失败")
        let interrupted = call("u5", tool: "update_up_next", arguments: [:], status: "cancelled")
        XCTAssertEqual(CodexAppActivity.label(interrupted)?.text, "更新下一步 · 已取消")
        let missing = call("u6", tool: "update_up_next", arguments: [:], status: "inProgress", complete: false)
        XCTAssertEqual(CodexAppActivity.label(missing)?.text, "正在更新下一步")
    }

    func testStringArgumentsAndOtherAppsAreReadWithoutInventingLabels() {
        let encoded = call("u7", tool: "update_up_next", arguments: .string("{\"status\":\"Ship it\"}"), status: "completed")
        XCTAssertEqual(CodexAppActivity.label(encoded)?.text, "Ship it")
        let other = call("x1", tool: "search", namespace: "other_app", arguments: ["status": "nope"])
        XCTAssertNil(CodexAppActivity.label(other))
        XCTAssertNil(CodexAppActivity.label(TimelineItem(turnID: "t", raw: ["id": "m", "type": "commandExecution", "command": "ls"])))
        let toggle = call("x2", tool: "set_thread_pinned", arguments: ["pinned": true], status: "completed")
        XCTAssertEqual(CodexAppActivity.label(toggle), CodexAppActivity.Label(text: "已置顶聊天", icon: "UpNext"))
        let unknownToggle = call("x3", tool: "set_thread_archived", arguments: [:], status: "inProgress", complete: false)
        XCTAssertEqual(CodexAppActivity.label(unknownToggle)?.text, "正在更新聊天归档状态")
    }
}
