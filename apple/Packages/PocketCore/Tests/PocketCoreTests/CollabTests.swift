import XCTest
@testable import PocketCore

/// Port of Android `Collab.kt`: links between conversations, agents' own slash commands and Pocket's context header.
final class CollabTests: XCTestCase {
    private func key(_ thread: String = "t") -> ThreadKey { ThreadKey(computer: "c", store: "s", thread: thread) }
    private func chat(_ thread: String = "t", agent: String? = nil) -> Chat {
        var raw: JSON = ["id": .string(thread)]
        if let agent { raw["agent"] = .string(agent) }
        return Chat(key: key(thread), runtimeID: "r", raw: raw)
    }

    // MARK: Agent commands

    func testAgentCommandsAreTrimmedCheckedAndDistinctByName() {
        let raw: JSON = [
            ["name": " /compact ", "description": " 压缩对话 ", "hint": " 保留要点 "],
            ["name": "compact", "description": "重复的"],
            ["name": "has space"],
            ["name": .string(String(repeating: "x", count: 65))],
            ["name": "/"],
            ["description": "没有名字"],
            "nope",
            ["name": "review", "hint": "  "],
        ]
        let commands = AgentCommand.list(raw)
        XCTAssertEqual(commands.map(\.name), ["compact", "review"])
        XCTAssertEqual(commands[0].description, "压缩对话")
        XCTAssertEqual(commands[0].hint, "保留要点")
        XCTAssertNil(commands[1].hint)
        XCTAssertEqual(commands[1].description, "")
        XCTAssertEqual(AgentCommand.list(.string("none")), [])
    }

    func testCommandsAreHeldOnlyForAnotherAgentsConversationThatListsAny() {
        let command = AgentCommand(name: "compact", description: "压缩")
        var held: [ThreadKey: [AgentCommand]] = [:]
        held = held.holding(chat("codex"), [command])
        XCTAssertNil(held[key("codex")])
        held = held.holding(chat("claude", agent: "claude"), [command])
        XCTAssertEqual(held[key("claude")], [command])
        held = held.holding(chat("claude", agent: "claude"), [])
        XCTAssertNil(held[key("claude")])
    }

    // MARK: Links

    func testCollabLinkReadsBothEndsAndDefaultsTheAgentAndName() {
        let link = CollabLink(raw: ["id": "l1", "kind": "handoff", "from": ["store": "s", "thread": "a", "title": "旧对话"],
                                     "to": ["store": "s2", "thread": "b", "agent": "claude"], "note": "继续", "status": "running", "createdAt": 10])
        XCTAssertEqual(link?.by, "user")
        XCTAssertEqual(link?.from.agent, "codex")
        XCTAssertEqual(link?.from.name, "Codex")
        XCTAssertEqual(link?.to.agent, "claude")
        XCTAssertEqual(link?.to.name, "Claude Code")
        XCTAssertEqual(link?.to.title, "")
        XCTAssertTrue(link?.handoff == true)
        XCTAssertTrue(link?.underWay == true)
        XCTAssertNil(link?.turn)
        XCTAssertEqual(link?.createdAt, 10)
        let delegate = CollabLink(raw: ["id": "l2", "kind": "delegate", "by": "agent", "from": [:], "to": [:], "status": "completed", "result": "done"])
        XCTAssertEqual(delegate?.handoff, false)
        XCTAssertEqual(delegate?.underWay, false)
        XCTAssertEqual(delegate?.result, "done")
        XCTAssertNil(CollabLink(raw: ["id": "l3", "kind": "other"]))
        XCTAssertNil(CollabLink(raw: ["id": "", "kind": "handoff"]))
        XCTAssertNil(CollabLink(raw: .string("x")))
    }

    func testLinkListKeepsTheFirstOfEachIDAndHoldingNeverGoesBackToStarting() {
        let links = CollabLink.list([
            ["id": "a", "kind": "handoff", "status": "running", "createdAt": 1],
            ["id": "a", "kind": "handoff", "status": "failed"],
            ["id": "b", "kind": "delegate", "status": "starting", "createdAt": 2],
            ["bad"],
        ])
        XCTAssertEqual(links.map(\.id), ["a", "b"])
        XCTAssertEqual(links[0].status, "running")
        var held = links
        held = held.holding(CollabLink(id: "a", kind: "handoff", from: CollabEnd(store: "", thread: "", agent: "codex", name: "Codex", title: ""),
                                       to: CollabEnd(store: "", thread: "", agent: "codex", name: "Codex", title: ""), status: "starting"))
        XCTAssertEqual(held.first { $0.id == "a" }?.status, "running")
        let done = CollabLink(id: "a", kind: "handoff", from: CollabEnd(store: "s", thread: "a", agent: "codex", name: "Codex", title: ""),
                              to: CollabEnd(store: "s", thread: "b", agent: "claude", name: "Claude Code", title: ""), status: "completed")
        held = held.holding(done)
        XCTAssertEqual(held.first { $0.id == "a" }, done)
        XCTAssertEqual(held.map(\.id), ["a", "b"])
        held = held.holding(CollabLink(id: "c", kind: "delegate", from: done.from, to: done.to, status: "starting"))
        XCTAssertEqual(held.map(\.id), ["a", "b", "c"])
    }

    func testCollabEndKnowsWhetherAConversationIsItsOwn() {
        let end = CollabEnd(store: "s", thread: "t", agent: "codex", name: "Codex", title: "对话")
        XCTAssertTrue(end.begun)
        XCTAssertTrue(end.isOf(chat("t")))
        XCTAssertFalse(end.isOf(chat("other")))
        XCTAssertFalse(end.isOf(nil))
        XCTAssertFalse(CollabEnd(store: "", thread: "t", agent: "codex", name: "Codex", title: "").isOf(chat("t")))
        XCTAssertFalse(CollabEnd(store: "s", thread: "", agent: "codex", name: "Codex", title: "").begun)
        XCTAssertEqual(end.key("computer"), ThreadKey(computer: "computer", store: "s", thread: "t"))
    }

    // MARK: Pocket context

    func testPocketContextIsSplitFromTheMessageItLeadsAndStripped() {
        let text = "<pocket-context kind=\"handoff\" from=\"thread-a\" agent=\"claude\" title=\"旧 &quot;对话&quot;\" body=\"x\">\n  ## 交接\n  把登录修完  \n</pocket-context>\n\n  请继续\n"
        let split = PocketContext.split(text)
        XCTAssertEqual(split?.0.kind, "handoff")
        XCTAssertEqual(split?.0.from, "thread-a")
        XCTAssertEqual(split?.0.agent, "claude")
        XCTAssertTrue(split?.0.handoff == true)
        XCTAssertEqual(split?.0.body, "## 交接\n  把登录修完")
        XCTAssertEqual(split?.1, "请继续\n")
        XCTAssertEqual(PocketContext.strip(text), "请继续\n")
        XCTAssertEqual(PocketContext.strip("普通消息"), "普通消息")
    }

    func testPocketContextDefaultsItsAgentAndReadsTeamAttributes() {
        let text = "<pocket-context kind=\"team\" dispatch=\"d1\" by=\"lead\" member=\"前端\" chain=\"c1\" depth=\"2\" intent=\"review\" of=\"后端\">任务</pocket-context>做"
        let context = PocketContext.split(text)?.0
        XCTAssertEqual(context?.agent, "codex")
        XCTAssertEqual(context?.team, true)
        XCTAssertEqual(context?.task, false)
        XCTAssertEqual(context?.concludes, false)
        XCTAssertEqual(context?.dispatch, "d1")
        XCTAssertEqual(context?.by, "lead")
        XCTAssertEqual(context?.member, "前端")
        XCTAssertEqual(context?.chain, "c1")
        XCTAssertEqual(context?.depth, 2)
        XCTAssertEqual(context?.intent, "review")
        XCTAssertEqual(context?.of, "后端")
        XCTAssertEqual(PocketContext.split(text)?.1, "做")
        let conclude = PocketContext.split("<pocket-context kind=\"team\" intent=\"conclude\">汇总</pocket-context>")?.0
        XCTAssertEqual(conclude?.concludes, true)
        XCTAssertNil(PocketContext.split(" 前 <pocket-context kind=\"team\">x</pocket-context>"))
        XCTAssertNil(PocketContext.split("<pocket-context kind=\"team\">x"))
        XCTAssertNil(PocketContext.split("</pocket-context><pocket-context>"))
    }

    func testStopNoticeNamesTheAgent() {
        XCTAssertEqual(AgentStopNotice.stopped("Claude Code"), "已停止 Claude Code 的后台；再发消息时会重新启动")
        XCTAssertEqual(AgentStopNotice.busy("Gemini CLI"), "Gemini CLI 正在工作，等这一轮结束后再停")
        XCTAssertEqual(AgentStopNotice.failed("Codex"), "没能停止 Codex 的后台")
    }
}
