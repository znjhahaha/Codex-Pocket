import XCTest
@testable import PocketCore

/// Port of Android `ConversationShortcutsTest.kt`.
final class ConversationShortcutsTests: XCTestCase {
    private func chat(_ id: String, _ title: String, updated: Int64, cwd: String = "D:/Work/pocket", computer: String = "pc", archived: Bool = false) -> Chat {
        var raw: JSON = ["id": .string(id), "updatedAt": .integer(updated), "cwd": .string(cwd), "name": .string(title)]
        if archived { raw["archived"] = true }
        return Chat(key: ThreadKey(computer: computer, store: "store", thread: id), runtimeID: "desktop", raw: raw)
    }

    func testTheNewestConversationsOfThisComputerAreOfferedAndArchivedOnesAreNot() {
        let chats = [chat("old", "旧的", updated: 10), chat("gone", "已归档", updated: 90, archived: true), chat("other", "别的电脑", updated: 80, computer: "pc-2"),
                     chat("a", "  修复  登录\n流程 ", updated: 50), chat("b", "", updated: 40, cwd: ""), chat("c", "第三条", updated: 30), chat("a", "同一条的旧副本", updated: 5)]
        let picked = ConversationShortcuts.pick(chats: chats, computer: "pc")
        XCTAssertEqual(picked.map { ThreadKey(encoded: $0.key)?.thread }, ["a", "b", "c"])
        // A title is one line; a conversation without one still has a name, and the project follows it.
        XCTAssertEqual(picked[0].label, "修复 登录 流程")
        XCTAssertEqual(picked[0].long, "修复 登录 流程 · pocket")
        XCTAssertEqual(picked[1].label, "未命名对话")
        XCTAssertEqual(picked[1].long, "未命名对话")
        XCTAssertLessThanOrEqual(ConversationShortcuts.pick(chats: [chat("x", String(repeating: "长", count: 80), updated: 1)], computer: "pc").first?.label.count ?? 99, 24)
    }

    func testSecondsAndMillisecondsAreComparedOnTheSameScaleAndKeysDecode() {
        XCTAssertEqual(ConversationShortcuts.homeUpdatedAtMilliseconds(0), 0)
        XCTAssertEqual(ConversationShortcuts.homeUpdatedAtMilliseconds(50), 50_000)
        XCTAssertEqual(ConversationShortcuts.homeUpdatedAtMilliseconds(1_700_000_000_000), 1_700_000_000_000)
        let chats = [chat("seconds", "秒", updated: 1_700_000_000), chat("millis", "毫秒", updated: 1_700_000_000_500)]
        XCTAssertEqual(ConversationShortcuts.pick(chats: chats, computer: "pc").map { ThreadKey(encoded: $0.key)?.thread }, ["millis", "seconds"])
        let key = ThreadKey(computer: "pc", store: "s", thread: "t")
        XCTAssertEqual(ThreadKey(encoded: key.encoded), key)
        XCTAssertNil(ThreadKey(encoded: "not a key"))
        XCTAssertNil(ThreadKey(encoded: "[\"pc\",\"\",\"t\"]"))
        XCTAssertEqual(ConversationShortcuts.projectName("D:/Work/pocket/"), "pocket")
        XCTAssertEqual(ConversationShortcuts.projectName("C:\\a\\b"), "b")
        XCTAssertEqual(ConversationShortcuts.projectName(""), "")
    }
}
