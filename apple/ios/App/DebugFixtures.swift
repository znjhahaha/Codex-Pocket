#if DEBUG
import Foundation
import PocketCore

extension PocketModel {
    /// Only the explicit UI-test launch argument enters this path; release builds contain no fixtures.
    func initializeFixture() async throws {
        testFixture = true
        let args = ProcessInfo.processInfo.arguments
        let index = args.firstIndex(of: "--ui-fixture")!
        let screen = args.indices.contains(index + 1) ? args[index + 1] : "home"
        let readingSession = screen == "reading" ? ProcessInfo.processInfo.environment["POCKET_READING_TEST_STORE"].flatMap(UUID.init(uuidString:)) : nil
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PocketUITests-" + (readingSession ?? UUID()).uuidString)
        store = try PocketStore(root: root)
        if screen == "first-run" { return }
        let code: JSON = ["v": 1, "expiresAt": .integer(Int64(Date().timeIntervalSince1970) + 3600), "relayUrl": "wss://fixture.invalid", "room": "test", "phoneToken": "test-token", "certificateSha256": .string(String(repeating: "a", count: 64)), "pairingToken": "test", "computerName": "我的 Mac"]
        let pair = try PairedComputer(code: PairingCode(text: code.encoded()), reply: ["computerId": "fixture", "deviceId": "test", "deviceSecret": "test", "computerName": "我的 Mac"])
        computer = pair; computers = [pair]; online = true
        if args.contains("--usage-fixture") { capabilities.insert("usage.v2") }
        let runtime = Runtime(["id": "runtime", "configStoreId": "account", "source": "desktop", "online": true, "capabilities": ["thread/start", "turn/start", "turn/steer", "thread/queue/add", "turn/interrupt", "model/list", "thread/edit/prepare"], "capabilityFields": ["thread/settings/update": ["serviceTier"]]])
        runtimes = [runtime]
        installReferenceFixtureIfRequested()
        let chat = Chat(key: ThreadKey(computer: pair.id, store: runtime.storeID, thread: "thread"), runtimeID: runtime.id, raw: ["id": "thread", "name": "让灵感收件箱更顺手", "preview": "待办的文字打开笔记，只有方框负责勾选。", "cwd": "/Users/pocket/Projects/Pocket"])
        let fixtureChats = [chat, Chat(key: ThreadKey(computer: pair.id, store: runtime.storeID, thread: "second"), runtimeID: runtime.id, raw: ["id": "second", "name": "整理本周的项目进展", "preview": "把完成的事、剩下的问题和下一步分别写清楚。", "cwd": "/Users/pocket/Projects/Notes"])]
        let reading = screen == "reading" || screen == "reading-loading"
        if !reading { chats = fixtureChats }
        for body in ["- [ ] 试一下新的手机界面\n- [x] 整理项目目录\n#Pocket", "周末去看展\n带上相机，记下喜欢的构图。\n#生活", "把零散的想法变成下一步\n每条笔记只放一个想法，之后再交给助理。 #工作"] { _ = try await createNote(body) }
        models = [NativeModel(["id": "model", "model": "fixture-model", "displayName": "测试模型", "description": "仅供界面测试", "supportedReasoningEfforts": [["reasoningEffort": "medium"], ["reasoningEffort": "high"]], "defaultReasoningEffort": "medium", "serviceTiers": ["fast"]])]
        modes = [["mode": "plan"]]; settings = SendSettings(model: "fixture-model", effort: "medium")
        assistant.read(["enabled": true, "ready": true, "fresh": true, "acceptingMessages": true, "runtimeId": "assistant-runtime", "scopeId": "assistant", "conversationId": "main", "settings": ["personality": "可靠、细心的项目伙伴", "tone": "直接、自然", "timezone": "Asia/Shanghai"], "messages": [["id": "u1", "role": "User", "text": "帮我整理今天的工作，先看 Pocket 的进展。"], ["id": "a1", "role": "Assistant", "text": "今天先把最影响体验的两件事做好。\n\n- 检查消息断线后是否保留\n- 走一遍灵感录入和待办勾选\n\n我会按这个顺序推进，需要你决定时再来问。"]], "tasks": [["id": "task", "prompt": "检查 Pocket 的日常使用流程", "status": "running", "detail": "正在检查消息与草稿"]], "operations": [], "schedules": [], "artifacts": [], "memories": [["id": "m1", "text": "先让日常流程顺手，再增加设置。"]]])
        if screen == "chat" || screen == "approval" || screen == "markdown" || screen == "markdown-math" || screen == "child" {
            selected = chat
            timeline.snapshot([["id": "turn", "status": "completed", "items": [
                ["id": "u", "type": "userMessage", "content": [["type": "text", "text": "把待办的点击范围改一下，文字点开笔记，方框只负责勾选。"]]],
                ["id": "r", "type": "reasoning", "summary": [["type": "summary_text", "text": "先检查卡片和复选框各自接收的手势。"]]],
                ["id": "f", "type": "fileChange", "status": "completed", "changes": [["path": "StashCard.swift", "diff": "@@ -12,2 +12,2 @@\n- onTapGesture { toggleTask() }\n+ onTapGesture { openNote() }"]]],
                ["id": "a", "type": "agentMessage", "text": "已经分开了两个点击区域。\n\n**方框**勾选待办，**文字**打开笔记。长按仍然选择整张卡片。\n\n```swift\nButton(action: toggleTask) {\n    TaskCheckbox(done: task.done)\n}\n```"]
            ]]])
            if screen == "markdown" {
                timeline.snapshot([["id": "markdown-turn", "status": "completed", "items": [
                    ["id": "markdown-answer", "type": "agentMessage", "text": "## 这次改动\n标题下面的说明保留为正文，**重点**与 `代码` 都可以选中。\n\n| 操作 | 结果 |\n| :--- | :--- |\n| 点击方框 | 勾选待办 |\n| 点击文字 | 打开笔记 |\n| 长按卡片 | 选择多个 |\n\n- [x] 保留原来的手势\n- [ ] 在手机上走一遍\n\n> 先把日常使用做顺手。\n\n```swift\n// Keep actions separate\nlet title = \"Pocket\"\nButton(action: toggleTask) {\n    TaskCheckbox(done: task.done)\n}\n```"]
                ]]])
            }
            if screen == "markdown-math" {
                timeline.snapshot([["id": "math-turn", "status": "completed", "items": [
                    ["id": "math-answer", "type": "agentMessage", "text": #"""
                    最后一个状态：

                    \[
                    \begin{aligned}
                    F(4,5)&=\max\{F(3,5),F(3,3)+16\}\\
                    &=\max\{33,22+16\}\\
                    &=38.
                    \end{aligned}
                    \]

                    - 选取 \(F(4,5)>F(3,5)\)
                    - 行内 $\frac{1}{2}+\sqrt{x}$ 与正文同行。

                    | 变量 | 结果 |
                    |---|---|
                    | \(x_i\) | $\sum_{i=1}^n i$ |

                    因此最终答案为：

                    \[\boxed{x^*=(1,1,0,1),\quad W=5,\quad V=38}\]
                    """#]
                ]]])
            }
            if screen == "child" {
                timeline.snapshot([["id": "parent-turn", "status": "completed", "items": [
                    ["id": "request", "type": "userMessage", "content": [["type": "text", "text": "检查这个模块的行为。"]]],
                    ["id": "collaboration", "type": "collabAgentToolCall", "receiverThreadIds": ["child-task"], "agentsStates": ["child-task": ["nickname": "Ada", "status": "completed", "message": "已经整理好检查结果。"]]],
                    ["id": "result", "type": "agentMessage", "text": "可以在子任务里查看原始结果，回来后继续这段对话。"]
                ]]])
            }
            if screen == "approval", let approval = PendingApproval(wrapper: ["runtimeId": "runtime", "event": ["id": 7, "method": "item/commandExecution/requestApproval", "params": ["threadId": "thread", "command": "swift test", "reason": "运行修改后的领域测试。", "cwd": "/Users/pocket/Projects/Pocket"]]]) { approvals = [approval] }
        }
        if screen == "gallery" || screen == "gallery-message" {
            galleryFixture = GalleryFixture()
            selected = chat
            timeline.snapshot([GalleryFixture.turn(child: false, message: screen == "gallery-message")])
        }
        if screen == "stash" { tab = 1 }
        if reading, let store {
            online = false
            if try await store.get(Timeline.self, bucket: "timeline", key: chat.id) == nil {
                var cached = Timeline()
                cached.snapshot((0..<60).map(readingFixtureTurn))
                let saved = screen == "reading-loading" ? ReadingPosition() : ReadingPosition(rowID: cached.items[20].id, followsLatest: false)
                try await store.put(saved, bucket: "reading", key: chat.id)
                try await store.put(cached, bucket: "timeline", key: chat.id)
            }
            chats = fixtureChats
        }
        if screen == "assistant" { tab = 2 }
        if screen == "settings" { tab = 3 }
    }
    func finishReadingFixture() {
        guard testFixture, ProcessInfo.processInfo.arguments.contains("reading-loading") else { return }
        timeline.snapshot((-8...60).map(readingFixtureTurn))
        historyLoading = false
    }
    private func readingFixtureTurn(_ index: Int) -> JSON {
        ["id": .string("reading-\(index)"), "status": .string(index == 60 ? "inProgress" : "completed"),
         "items": [["id": "answer", "type": "agentMessage", "text": .string("阅读位置 \(index)\n\n这是一段保留在电脑上的工作记录。离开后回来，仍然从正在看的消息继续阅读。")]]]
    }
    func streamReadingFixture() {
        guard testFixture, timeline.activeTurn == "reading-60" else { return }
        let delta = timeline.items.last?.text.hasSuffix("流式开始") == true
            ? String(repeating: "\n\n会话中持续送达的内容。", count: 40) + "\n\n流式末尾"
            : "\n\n流式开始"
        timeline.apply(["method": "item/agentMessage/delta", "params": ["turnId": "reading-60", "itemId": "answer", "delta": .string(delta)]])
    }
    func fixtureChildHistory(_ id: String) -> Timeline? {
        guard testFixture, id == "child-task" else { return nil }
        var history = Timeline()
        if galleryFixture != nil {
            history.snapshot([GalleryFixture.turn(child: true)])
            return history
        }
        history.snapshot([["id": "child-turn", "status": "completed", "items": [
            ["id": "child-result", "type": "agentMessage", "text": "子任务保留了原始结果。\n\n- 已检查输入与输出\n- 主对话的草稿保持原样"]
        ]]])
        return history
    }
}
#endif
