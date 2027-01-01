import XCTest
@testable import PocketCore

/// Port of Android `ProjectTasks.kt` and `TaskCenter.kt`: followed messages become task cards across lanes.
final class TaskCenterTests: XCTestCase {
    private let computer = "computer"
    private func key(_ thread: String = "t", store: String = "s") -> ThreadKey { ThreadKey(computer: computer, store: store, thread: thread) }
    private func chat(_ thread: String = "t", status: String = "idle", runtime: String = "r", cwd: String = "/work/app") -> Chat {
        Chat(key: key(thread), runtimeID: runtime, raw: ["id": .string(thread), "name": .string("对话 \(thread)"), "status": .string(status), "cwd": .string(cwd), "runtimeId": .string(runtime)])
    }
    private func follow(_ thread: String = "t", message: String = "m1", title: String = "修好登录", project: String = "/work/app",
                        turns: [String] = ["turn1"], accepted: Bool = false, ended: Bool = false) -> Follow {
        Follow(thread: key(thread), message: message, title: title, project: project, turns: turns, accepted: accepted, ended: ended)
    }

    // MARK: Follow

    func testFollowIDIsTheThreadAndMessageAndSurvivesItsJSONRoundTrip() {
        let task = follow(turns: ["a", "b"], accepted: true, ended: true)
        XCTAssertEqual(task.id, try! JSON.array([.string(key().encoded), "m1"]).encoded())
        let restored = Follow(json: task.json())
        XCTAssertEqual(restored, task)
        XCTAssertEqual(restored?.project, "/work/app")
    }

    func testAFollowWithoutTurnsOrThreadCannotBeRead() {
        XCTAssertNil(Follow(json: ["thread": .string(key().encoded), "message": "m1", "turns": []]))
        XCTAssertNil(Follow(json: ["thread": "not a key", "message": "m1", "turns": ["a"]]))
        XCTAssertNil(Follow(json: ["message": "m1", "turns": ["a"]]))
        XCTAssertNil(Follow(json: .string("x")))
    }

    func testAttachOnlyAddsANewTurnOfTheSameConversationAndReopensTheTask() {
        let task = follow(turns: ["a"], accepted: true, ended: true)
        let attached = task.attach(owner: key(), turn: "b")
        XCTAssertEqual(attached.turns, ["a", "b"])
        XCTAssertFalse(attached.accepted)
        XCTAssertFalse(attached.ended)
        XCTAssertEqual(task.attach(owner: key(), turn: "a"), task)
        XCTAssertEqual(task.attach(owner: key(), turn: ""), task)
        XCTAssertEqual(task.attach(owner: key("other"), turn: "b"), task)
        XCTAssertEqual(task.attach(owner: key(store: "other"), turn: "b"), task)
    }

    func testEvidenceKeepsTheFollowedTurnsMessagesOnly() {
        var timeline = Timeline()
        timeline.snapshot([
            ["id": "turn1", "status": "completed", "items": [
                ["id": "u", "type": "userMessage", "content": [["type": "text", "text": "修好登录"]]],
                ["id": "c", "type": "commandExecution", "command": "swift test"],
                ["id": "a", "type": "agentMessage", "text": "改好了"]]],
            ["id": "turn2", "status": "completed", "items": [
                ["id": "u2", "type": "userMessage", "content": [["type": "text", "text": "另一件事"]]],
                ["id": "a2", "type": "agentMessage", "text": "别的回复"]]]])
        XCTAssertEqual(follow().evidence(timeline), "修好登录\nuserMessage: 修好登录\nagentMessage: 改好了")
        XCTAssertEqual(follow(turns: ["turn1", "turn2"]).evidence(timeline), "修好登录\nuserMessage: 修好登录\nagentMessage: 改好了\nuserMessage: 另一件事\nagentMessage: 别的回复")
        XCTAssertNil(follow(turns: ["missing"]).evidence(timeline))
    }

    func testEvidenceTruncatesEachMessageAndTheWholeExcerpt() {
        var single = Timeline()
        single.snapshot([["id": "t", "status": "completed", "items": [
            ["id": "a", "type": "agentMessage", "text": .string(String(repeating: "a", count: 3000))]]]])
        XCTAssertEqual(follow(turns: ["t"]).evidence(single), "修好登录\nagentMessage: " + String(repeating: "a", count: 2000))
        // Each message is cut to 2000 first; four of them overflow the 7000 kept, so the earliest is dropped.
        var whole = Timeline()
        let items: [JSON] = ["a", "b", "c", "d"].map { letter -> JSON in
            ["id": .string(letter), "type": "agentMessage", "text": .string(String(repeating: letter, count: 9000))]
        }
        whole.snapshot([["id": "t", "status": "completed", "items": .array(items)]])
        let evidence = follow(turns: ["t"]).evidence(whole)!
        XCTAssertEqual(evidence.count, "修好登录\n".count + 7000)
        // The 7000 kept begin inside the first message's text, after 1045 of its 2000 letters.
        XCTAssertTrue(evidence.hasPrefix("修好登录\n" + String(repeating: "a", count: 955) + "\n"))
        XCTAssertTrue(evidence.hasSuffix("agentMessage: " + String(repeating: "d", count: 2000)))
        XCTAssertFalse(evidence.contains(String(repeating: "b", count: 2001)))
        XCTAssertNil(follow(turns: ["t"]).evidence(Timeline()))
    }

    func testATaskIsTitledByTheRequestNotTheAttachmentWrapper() {
        let wrapped = "# Files mentioned by the user:\n\n## main.swift: /work/main.swift\nImage attachment: true\n## My request:\n把登录修好  "
        XCTAssertEqual(Follow.request(wrapped), "把登录修好")
        XCTAssertEqual(Follow.title(for: wrapped, chatTitle: "对话"), "把登录修好")
        XCTAssertEqual(Follow.request("直接说的话"), "直接说的话")
        XCTAssertEqual(Follow.request("# Files mentioned by the user:\nno request here"), "# Files mentioned by the user:\nno request here")
        XCTAssertEqual(Follow.title(for: "  \n ", chatTitle: "对话 t"), "对话 t")
        XCTAssertEqual(Follow.title(for: String(repeating: "长", count: 200), chatTitle: "对话"), String(repeating: "长", count: 160))
    }

    // MARK: Rows

    private func rows(_ follows: [Follow], chats: [Chat], selected: ThreadKey? = nil, timeline: Timeline? = nil,
                      cached: [ThreadKey: Timeline] = [:], approvals: [PendingApproval] = [], status: (Chat) -> String = { _ in "idle" }) -> [TaskCenter.Row] {
        TaskCenter.rows(follows: follows, chats: chats, computerID: computer, selected: selected, timeline: timeline,
                        cached: { cached[$0] }, approvals: approvals, status: status)
    }

    func testPendingAndRunningConversationsAreRowsAndTheirFollowedTaskIsNotRepeated() {
        let running = chat("t", status: "inProgress")
        var timeline = Timeline()
        timeline.activeTurn = "turn2"
        let task = follow(turns: ["turn1", "turn2"], ended: false)
        let result = rows([task], chats: [running, chat("other")], selected: key("t"), timeline: timeline, status: { $0.key.thread == "t" ? "inProgress" : "idle" })
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].lane, .active)
        XCTAssertEqual(result[0].follow, task)
        XCTAssertEqual(result[0].action, "运行中")
        XCTAssertEqual(result[0].title, "修好登录")
        XCTAssertEqual(result[0].cwd, "/work/app")
    }

    func testAFinishedFollowOfAnotherTurnStaysInItsOwnLane() {
        let running = chat("t", status: "inProgress")
        var timeline = Timeline(); timeline.activeTurn = "turn2"
        let older = follow(message: "m1", turns: ["turn1"], ended: true)
        let newer = follow(message: "m2", turns: ["turn2"])
        let result = rows([older, newer], chats: [running], selected: key("t"), timeline: timeline, status: { _ in "inProgress" })
        XCTAssertEqual(result.map(\.lane), [.active, .review])
        XCTAssertEqual(result.map(\.follow), [newer, older])
        XCTAssertEqual(result[1].action, "")
    }

    func testCachedTimelineIsUsedForConversationsThatAreNotOpen() {
        let running = chat("t", status: "inProgress")
        var cached = Timeline(); cached.activeTurn = "turn1"
        cached.items = [TimelineItem(turnID: "turn1", raw: ["id": "cmd", "type": "commandExecution", "command": "swift test"], complete: false)]
        let result = rows([], chats: [running], selected: nil, cached: [key("t"): cached], status: { _ in "inProgress" })
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].action, "swift test")
        XCTAssertNil(result[0].follow)
    }

    func testPendingConversationWaitsForApprovalOrAnswer() {
        let waiting = chat("t", status: "pending")
        let approval = PendingApproval(wrapper: ["runtimeId": "r", "event": ["id": 1, "method": "item/commandExecution/requestApproval", "params": ["threadId": "t", "turnId": "turn1"]]])!
        let asked = PendingApproval(wrapper: ["runtimeId": "r", "event": ["id": 2, "method": "item/tool/requestUserInput", "params": ["threadId": "t"]]])!
        let approved = rows([], chats: [waiting], approvals: [approval], status: { _ in "pending" })
        XCTAssertEqual(approved.map(\.action), ["等待审批"])
        XCTAssertEqual(approved.map(\.lane), [.pending])
        let question = rows([], chats: [waiting], approvals: [asked], status: { _ in "pending" })
        XCTAssertEqual(question.map(\.action), ["等待回答"])
        // Another conversation's approval says nothing about this one.
        let other = PendingApproval(wrapper: ["runtimeId": "r", "event": ["id": 3, "method": "item/commandExecution/requestApproval", "params": ["threadId": "elsewhere"]]])!
        let unrelated = rows([], chats: [waiting], approvals: [other], status: { _ in "pending" })
        XCTAssertEqual(unrelated.map(\.action), ["等待回答"])
    }

    func testApprovalTurnDecidesWhichFollowedTaskIsRunning() {
        let waiting = chat("t", status: "pending")
        let approval = PendingApproval(wrapper: ["runtimeId": "r", "event": ["id": 1, "method": "item/commandExecution/requestApproval", "params": ["threadId": "t", "turnId": "turn1"]]])!
        let task = follow(turns: ["turn1"])
        let result = rows([task], chats: [waiting], approvals: [approval], status: { _ in "pending" })
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].follow, task)
        XCTAssertEqual(result[0].action, "等待审批")
    }

    func testPlanProgressAndActiveStepNameTheAction() {
        let running = chat("t", status: "inProgress")
        var timeline = Timeline(); timeline.activeTurn = "turn1"
        let plan: JSON = ["method": "turn/plan/updated", "params": ["threadId": "t", "turnId": "turn1", "explanation": "计划", "plan": [
            ["step": "读代码", "status": "completed"], ["step": "改测试", "status": "in_progress"], ["step": "运行", "status": "pending"]]]]
        timeline.apply(plan)
        timeline.items = [TimelineItem(turnID: "turn1", raw: ["id": "cmd", "type": "commandExecution", "command": "swift test"], complete: false)]
        let result = rows([], chats: [running], selected: key("t"), timeline: timeline, status: { _ in "inProgress" })
        XCTAssertEqual(result.map(\.action), ["改测试"])
        XCTAssertEqual(result.map(\.done), [1])
        XCTAssertEqual(result.map(\.total), [3])
    }

    func testPlanSnapshotWithoutActiveStepFallsBackToUpNextThenTheRunningWork() {
        let running = chat("t", status: "inProgress")
        var timeline = Timeline(); timeline.activeTurn = "turn1"
        timeline.items = [
            TimelineItem(turnID: "turn1", raw: ["id": "up", "type": "mcpToolCall", "server": "codex_app", "tool": "update_up_next", "arguments": ["status": "等构建完成"], "status": "inProgress"], complete: false),
            TimelineItem(turnID: "turn1", raw: ["id": "cmd", "type": "commandExecution", "command": "swift test"], complete: false)]
        XCTAssertEqual(rows([], chats: [running], selected: key("t"), timeline: timeline, status: { _ in "inProgress" }).map(\.action), ["等构建完成"])
        timeline.items.removeFirst()
        XCTAssertEqual(rows([], chats: [running], selected: key("t"), timeline: timeline, status: { _ in "inProgress" }).map(\.action), ["swift test"])
        timeline.items = [TimelineItem(turnID: "turn1", raw: ["id": "fc", "type": "fileChange", "changes": []], complete: false)]
        XCTAssertEqual(rows([], chats: [running], selected: key("t"), timeline: timeline, status: { _ in "inProgress" }).map(\.action), ["运行中"])
        timeline.items = [TimelineItem(turnID: "turn1", raw: ["id": "mcp", "type": "mcpToolCall", "server": "github", "tool": "search_issues", "status": "inProgress"], complete: false)]
        XCTAssertEqual(rows([], chats: [running], selected: key("t"), timeline: timeline, status: { _ in "inProgress" }).map(\.action), ["search_issues"])
    }

    func testPlanWithMissingStepFieldsIsNotAPlan() {
        XCTAssertNil(TaskCenter.plan(["params": ["plan": [["step": "a"]]]]))
        XCTAssertNil(TaskCenter.plan(["params": ["plan": "nope"]]))
        XCTAssertNil(TaskCenter.plan(["params": [:]]))
        let parsed = TaskCenter.plan(["params": ["plan": [["step": "a", "status": "in_progress"], ["step": "b", "status": "completed"]]]])
        XCTAssertEqual(parsed?.steps, [TaskCenter.PlanStep(text: "a", status: "inProgress"), TaskCenter.PlanStep(text: "b", status: "completed")])
        XCTAssertEqual(parsed?.completed, 1)
        XCTAssertEqual(parsed?.activeStep?.text, "a")
    }

    func testDescribeNamesTheCommandOrComputerStepButNotFiles() {
        XCTAssertEqual(TaskCenter.describe(TimelineItem(turnID: "t", raw: ["type": "commandExecution", "command": "npm test"])), "npm test")
        XCTAssertEqual(TaskCenter.describe(TimelineItem(turnID: "t", raw: ["type": "commandExecution", "command": "", "aggregatedOutput": "line"])), "")
        XCTAssertEqual(TaskCenter.describe(TimelineItem(turnID: "t", raw: ["type": "fileChange"])), "")
        XCTAssertEqual(TaskCenter.describe(TimelineItem(turnID: "t", raw: ["type": "mcpToolCall", "server": "cua_repl", "arguments": ["title": "  打开设置\n第二行 "]])), "打开设置")
        XCTAssertEqual(TaskCenter.describe(TimelineItem(turnID: "t", raw: ["type": "mcpToolCall", "server": "mcp__cua_repl", "arguments": ["title": "  "]])), "")
        XCTAssertEqual(TaskCenter.describe(TimelineItem(turnID: "t", raw: ["type": "mcpToolCall", "pluginId": "unified-computer-use@1", "arguments": ["title": .string(String(repeating: "x", count: 100))]])), String(repeating: "x", count: 80))
        XCTAssertEqual(TaskCenter.describe(TimelineItem(turnID: "t", raw: ["type": "mcpToolCall", "appContext": ["actionName": "发消息"], "tool": "send"])), "发消息")
        XCTAssertEqual(TaskCenter.describe(TimelineItem(turnID: "t", raw: ["type": "mcpToolCall", "tool": "send"])), "send")
    }

    func testFollowedTasksWithoutARunningConversationAreSortedIntoTheirLanes() {
        let done = follow(message: "d", turns: ["1"], accepted: true, ended: true)
        let review = follow(message: "r", turns: ["1"], ended: true)
        let following = follow(message: "f", turns: ["1"])
        let otherComputer = Follow(thread: ThreadKey(computer: "elsewhere", store: "s", thread: "t"), message: "x", title: "x", project: "", turns: ["1"])
        let result = rows([done, review, following, otherComputer], chats: [])
        XCTAssertEqual(result.map(\.lane), [.review, .following, .done])
        XCTAssertEqual(result.map(\.title), ["修好登录", "修好登录", "修好登录"])
        XCTAssertEqual(result.map(\.chat), [nil, nil, nil])
        XCTAssertEqual(result.map(\.action), ["", "", ""])
    }

    func testFollowedTaskFindsItsConversationAmongChats() {
        let review = follow(message: "r", turns: ["1"], ended: true)
        let result = rows([review], chats: [chat("t")])
        XCTAssertEqual(result.first?.chat?.key, key("t"))
        XCTAssertEqual(result.first?.title, "修好登录")
        XCTAssertEqual(result.first?.cwd, "/work/app")
    }

    func testHomeStatusNamesWaitingWorkAndKeepsSignalsVisibleOffline() {
        func status(_ raw: JSON = ["id": "t"], approval: Bool = false, blocking: Bool = false, online: Bool = true, selected: Bool = false, active: Bool = false) -> String {
            TaskCenter.homeStatus(chat: Chat(key: key(), runtimeID: "r", raw: raw), approval: approval, blockingCommand: blocking, online: online, selected: selected, activeTurn: active)
        }
        XCTAssertEqual(status(approval: true), "pending")
        XCTAssertEqual(status(blocking: true), "unknown")
        XCTAssertEqual(status(["status": ["type": "active"]], selected: true, active: true), "inProgress")
        XCTAssertEqual(status(["status": ["type": "active"]], online: false), "lastRunning")
        XCTAssertEqual(status(["status": ["type": "systemError"]], online: false), "failed")
        XCTAssertEqual(status(["status": "waitingOnApproval"], online: false), "pending")
        XCTAssertEqual(status(["status": "unknown"], online: false), "unknown")
        XCTAssertEqual(status(["status": "idle"], online: false), "offline")
        XCTAssertEqual(status(["status": "completed"], online: true), "completed")
        XCTAssertEqual(status([:], online: true), "idle")
        // An open conversation's running turn outranks its stored status while connected.
        XCTAssertEqual(status(["status": "idle"], selected: true, active: true), "inProgress")
        XCTAssertEqual(status(["status": "completed"], selected: true, active: false), "completed")
    }

    func testHookRequestsAreNotWaitingForTheReader() {
        XCTAssertTrue(TaskCenter.isHook("hooks/run"))
        XCTAssertTrue(TaskCenter.isHook("hookPrompt"))
        XCTAssertTrue(TaskCenter.isHook("item/hook_started"))
        XCTAssertFalse(TaskCenter.isHook("item/commandExecution/requestApproval"))
        XCTAssertFalse(TaskCenter.isHook("item/tool/requestUserInput"))
    }

    func testPlanEventsStayOutOfTheDisplayedItemsAndSurviveTheCache() throws {
        var timeline = Timeline()
        timeline.apply(["method": "turn/plan/updated", "params": ["threadId": "t", "turnId": "turn1", "plan": [["step": "a", "status": "in_progress"]]]])
        XCTAssertTrue(timeline.items.isEmpty)
        XCTAssertNotNil(timeline.plans["turn1"])
        let restored = try JSONDecoder().decode(Timeline.self, from: JSONEncoder().encode(timeline))
        XCTAssertEqual(restored.plans, timeline.plans)
    }
}
