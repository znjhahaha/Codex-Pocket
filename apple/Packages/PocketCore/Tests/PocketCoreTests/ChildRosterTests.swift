import XCTest
@testable import PocketCore

final class ChildRosterTests: XCTestCase {
    let parent = Chat(key: ThreadKey(computer: "computer", store: "store", thread: "parent"), runtimeID: "runtime", raw: ["id": "parent", "cwd": "/work"])
    func testOnlyCollaborationRecordsEstablishChildrenAndPreserveProfile() {
        var timeline = Timeline()
        timeline.snapshot([["id": "turn", "status": "completed", "items": [
            ["id": "tool", "type": "collabAgentToolCall", "senderThreadId": "parent", "receiverThreadIds": ["parent", "child"], "prompt": "Read the module", "agentsStates": ["child": ["nickname": "Ada", "status": "completed", "message": "Reviewed"]]],
            ["id": "ordinary", "type": "mcpToolCall", "receiverThreadIds": ["not-a-child"]]
        ]]])
        let children = ChildRoster.chats(parent: parent, timeline: timeline, directory: [])
        XCTAssertEqual(children.map(\.key.thread), ["child"])
        XCTAssertEqual(children[0].key.store, "store"); XCTAssertEqual(children[0].key.computer, "computer")
        XCTAssertEqual(children[0].title, "Ada"); XCTAssertEqual(children[0].preview, "Reviewed")
        XCTAssertEqual(children[0].raw["status"], "completed")
    }
    func testParentToolCompletionIsNotChildCompletionAndContactPreservesState() {
        var timeline = Timeline()
        timeline.snapshot([["id": "turn", "status": "completed", "items": [
            ["id": "spawn", "type": "collabAgentToolCall", "status": "completed", "receiverThreadIds": ["child"], "agentsStates": ["child": ["status": "running"]]],
            ["id": "contact", "type": "subAgentActivity", "agentThreadId": "child", "kind": "interacted"]
        ]]])
        XCTAssertEqual(ChildRoster.chats(parent: parent, timeline: timeline, directory: [])[0].raw["status"], "running")
    }
    func testDirectoryChildrenCannotCrossComputerOrProfile() {
        let foreign = Chat(key: ThreadKey(computer: "elsewhere", store: "store", thread: "child"), runtimeID: "r", raw: ["parentThreadId": "parent"])
        let foreignStore = Chat(key: ThreadKey(computer: "computer", store: "other", thread: "child"), runtimeID: "r", raw: ["parentThreadId": "parent"])
        XCTAssertTrue(ChildRoster.chats(parent: parent, timeline: Timeline(), directory: [foreign, foreignStore]).isEmpty)
    }
}
