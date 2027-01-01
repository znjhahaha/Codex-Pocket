import XCTest
@testable import PocketCore

/// Port of Android `Team.kt`: teams in a conversation as the phone reads them, mentions, verdicts and outgoing words.
final class TeamTests: XCTestCase {
    private func member(_ name: String, _ agent: String = "claude", thread: String = "", status: String = "idle", waiting: Int = 0) -> JSON {
        let store = thread.isEmpty ? "" : (agent == "claude" ? "claude-store" : "store")
        return [
            "name": .string(name), "agent": .string(agent), "agentName": .string(agent == "claude" ? "Claude Code" : "Codex"), "model": .null,
            "brief": "web/ only", "store": .string(store), "thread": .string(thread), "status": .string(status), "turn": .null, "error": .null,
            "waiting": .integer(Int64(waiting)),
        ]
    }

    private func room(_ members: [JSON], id: String = "r1", notice: String? = nil) -> JSON {
        let raw: JSON = [
            "id": .string(id),
            "lead": ["store": "store", "thread": "c", "agent": "codex", "name": "Codex"],
            "cwd": "D:/work", "title": "修复登录页", "members": .array(members),
            "notice": notice.map { JSON.string($0) } ?? .null, "updatedAt": 7,
        ]
        return raw
    }

    private func chat(_ store: String = "store", _ thread: String = "c", agent: String? = nil) -> Chat {
        var raw: JSON = ["id": .string(thread)]
        if let agent { raw["agent"] = .string(agent) }
        return Chat(key: ThreadKey(computer: "pc", store: store, thread: thread), runtimeID: "r", raw: raw)
    }

    func testRoomIsReadAsTheComputerKeepsIt() {
        let read = TeamRoom.from(room([member("前端", thread: "a", status: "running", waiting: 2), member("后端", "codex")]))
        let parsed = try? XCTUnwrap(read)
        guard let parsed else { return }
        XCTAssertEqual(parsed.members.map(\.name), ["前端", "后端"])
        let front = parsed.member("前端")
        XCTAssertEqual(front?.begun, true)
        XCTAssertEqual(front?.busy, true)
        XCTAssertEqual(front?.waiting, 2)
        XCTAssertEqual(front?.key("pc"), ThreadKey(computer: "pc", store: "claude-store", thread: "a"))
        XCTAssertEqual(front?.role, TeamRole(name: "前端", agent: "claude", model: nil, brief: "web/ only"))
        XCTAssertEqual(parsed.member("后端")?.begun, false)
        XCTAssertEqual(parsed.member("后端")?.agentName, "Codex")
        XCTAssertTrue(parsed.leads(chat()))
        XCTAssertFalse(parsed.leads(chat("claude-store", "a", agent: "claude")))
        XCTAssertEqual(parsed.working.map(\.name), ["前端"])
        XCTAssertNil(TeamRoom.from(.string("room")))
        XCTAssertNil(TeamRoom.from(["title": "no id"]))
        // Duplicates are kept once.
        let twice = TeamRoom.from(room([member("前端", thread: "a"), member("前端", thread: "b")]))
        XCTAssertEqual(twice?.members.map(\.thread), ["a"])
        XCTAssertEqual(TeamRoom.list(.array([room([], id: "r1"), room([], id: "r2"), room([], id: "r1")])).map(\.id), ["r1", "r2"])
        // Told again, a room is as the computer now has it; one taken out of its conversation is gone; a new one is added.
        let idle = room([member("前端", thread: "a")], notice: "chain_limit")
        XCTAssertEqual([parsed].holding(idle).map(\.notice), ["chain_limit"])
        let removed: JSON = ["id": "r1", "removed": true]
        XCTAssertTrue([parsed].holding(removed).isEmpty)
        XCTAssertEqual([parsed].holding(room([member("评审")], id: "r2")).map(\.id), ["r1", "r2"])
        XCTAssertEqual([parsed].holding(.null), [parsed])
    }

    func testRulesHeldAndWhatAMemberIsAt() {
        var told = member("前端", thread: "a", status: "running", waiting: 1)
        told["asked"] = ["id": "d1", "by": "lead", "text": "做登录页", "at": 10, "intent": .null, "chain": "c1"]
        told["said"] = ["text": "上次做完了", "at": 9]
        told["queued"] = [["id": "q1", "by": "后端", "text": "再接一下"]]
        told["startedAt"] = 1000
        told["turns"] = 3
        var raw = room([told, member("评审", "codex")])
        raw["rules"] = ["delegate": false, "relay": true, "conclude": false, "depth": 3]
        raw["held"] = [
            ["id": "h1", "by": "lead", "to": "前端", "text": "改标题", "reason": "delegate_off", "at": 4],
            ["id": "", "to": "前端"],
        ]
        let read = TeamRoom.from(raw)
        let front = read?.member("前端")
        XCTAssertEqual(front?.asked, TeamAsked(id: "d1", by: "lead", text: "做登录页", at: 10, intent: nil, chain: "c1"))
        XCTAssertEqual(front?.asked?.review, false)
        XCTAssertEqual(front?.said, TeamSaid(text: "上次做完了", at: 9))
        XCTAssertEqual(front?.queued, [TeamQueued(id: "q1", by: "后端", text: "再接一下")])
        XCTAssertEqual(front?.startedAt, 1000)
        XCTAssertEqual(front?.turns, 3)
        XCTAssertEqual(read?.rules, TeamRules(delegate: false, relay: true, conclude: false, depth: 3))
        XCTAssertEqual(read?.held, [TeamHeld(id: "h1", by: "lead", to: "前端", text: "改标题", reason: "delegate_off")])
        // A computer that tells none of this: nothing is known of what a member is at, and the rules are the usual ones.
        let plain = TeamRoom.from(room([member("前端", thread: "a")]))
        XCTAssertNil(plain?.members.first?.asked)
        XCTAssertNil(plain?.members.first?.said)
        XCTAssertEqual(plain?.members.first?.queued, [])
        XCTAssertEqual(plain?.rules, TeamRules())
        XCTAssertEqual(plain?.held, [])
        XCTAssertEqual(TeamRules.from(.null), TeamRules())
        XCTAssertEqual(TeamRules.from(["depth": 0]).depth, 1)
        XCTAssertEqual(TeamRules.from(["depth": 9]).depth, 3)
        XCTAssertEqual(TeamRules(relay: false, depth: 1).json, ["delegate": true, "relay": false, "conclude": true, "depth": 1])
        // Who reviews: a member whose name or part says so comes first, and never one whose own work it is.
        XCTAssertEqual(read?.reviewers().map(\.name), ["评审", "前端"])
        XCTAssertEqual(read?.reviewers(of: ["前端"]).map(\.name), ["评审"])
        XCTAssertEqual(plain?.reviewers(of: ["前端"]).map(\.name), [])
        var part = member("小助手", "codex")
        part["brief"] = "负责审阅改动\n第二行"
        XCTAssertEqual(TeamMember.from(part)?.reviews, true)
        var later = member("小助手", "codex")
        later["brief"] = "第一行\nreview later"
        XCTAssertEqual(TeamMember.from(later)?.reviews, false)
    }

    func testANameIsOneWordThatCanStandAfterAnAt() {
        for name in ["前端", "QA", "back-end", "测试2"] { XCTAssertTrue(TeamRole.validName(name), name) }
        for name in ["", "前 端", "@前端", "前端,后端", "lead", "User", String(repeating: "名", count: 25), "a\"b"] {
            XCTAssertFalse(TeamRole.validName(name), name)
        }
        XCTAssertEqual(TeamRole(name: " 前端 ", agent: "claude", model: " ", brief: " web ").json, ["name": "前端", "agent": "claude", "brief": "web"])
        XCTAssertNil(TeamRole.from(["agent": "claude"]))
        XCTAssertEqual(TeamRole.from(["name": "前端", "agent": " "])?.agent, "codex")
        XCTAssertEqual(TeamTemplate.list([["id": "t1", "name": "常见", "cwd": " ", "roles": [["name": "前端"]]]]).first?.roles, [TeamRole(name: "前端")])
    }

    func testAMessageAddressesTheMembersItNamesAnywhereButInCode() {
        let names = ["前端", "后端", "QA", "前端测试"]
        XCTAssertEqual(TeamMentions.addressed("@前端 做登录页，@后端 出接口", names: names), ["前端", "后端"])
        XCTAssertEqual(TeamMentions.addressed("请@前端做登录页", names: names), ["前端"])
        XCTAssertEqual(TeamMentions.addressed("@前端测试 跑一遍", names: names), ["前端测试"])
        XCTAssertEqual(TeamMentions.addressed("@qa check it, mail me at a@QA.dev, see `@后端` and @QAs", names: names), ["QA"])
        XCTAssertEqual(TeamMentions.addressed("```\n@前端\n```\n没有人", names: names), [])
        XCTAssertEqual(TeamMentions.addressed("@前端 @前端 两次", names: names), ["前端"])
        XCTAssertEqual(TeamMentions.addressed("没有叫谁", names: names), [])
        XCTAssertEqual(TeamMentions.addressed("@前端", names: []), [])
        XCTAssertEqual(TeamMentions.without("@前端 做登录页，@后端 出接口", names: names), "做登录页，出接口")
    }

    func testAReviewSaysWhetherAnythingMustBeFixedAndHowMuchItFound() {
        let finding = #"::code-comment{title="[P1] 按钮不发请求" body="加上 fetch" file="index.html" start=3 priority=1}"#
        XCTAssertEqual(TeamVerdict.of("看过了。\n\n\(finding)\n\(finding)\n\n::review{verdict=\"changes\"}"), TeamVerdict(pass: false, findings: 2))
        XCTAssertEqual(TeamVerdict.of("没有问题。\n\n::review{verdict=\"pass\"}"), TeamVerdict(pass: true, findings: 0))
        XCTAssertEqual(TeamVerdict.of(finding), TeamVerdict(pass: nil, findings: 1))
        XCTAssertNil(TeamVerdict.of("做完了，没什么要说的。"))
        XCTAssertNil(TeamVerdict.of("`::review{verdict=\"pass\"}` is how a review ends"))
        // A verdict quoted in a code block is an example, whatever fence it stands in; one after the block is the verdict.
        let example = "结尾应当这样写：\n\n```text\n::review{verdict=\"pass\"}\n```\n\n还没看完。"
        XCTAssertNil(TeamVerdict.of(example))
        XCTAssertNil(TeamVerdict.of(example.replacingOccurrences(of: "```", with: "~~~~")))
        XCTAssertEqual(TeamVerdict.of(example + "\n\n::review{verdict=\"changes\"}"), TeamVerdict(pass: false, findings: 0))
        XCTAssertNil(TeamVerdict.of("````\n```\n::review{verdict=\"pass\"}\n````"))
    }

    func testWhatAMemberWasAskedIsReadOutOfPocketContext() {
        let said = "<pocket-context kind=\"team\" dispatch=\"d5\" by=\"user\" member=\"评审\" from=\"x\" agent=\"user\" title=\"修复登录页\" chain=\"c7\" depth=\"0\" intent=\"review\" of=\"前端,后端\">\nYou are 「评审」…\n</pocket-context>\n\n审一下"
        guard let (context, words) = PocketContext.split(said) else { return XCTFail("context") }
        let ask = TeamAsk.of(context: context, text: words)
        XCTAssertEqual(ask?.review, true)
        XCTAssertEqual(ask?.of, ["前端", "后端"])
        XCTAssertEqual(ask?.chain, "c7")
        XCTAssertEqual(ask?.text, "审一下")
        XCTAssertEqual(ask?.byReader, true)
        let conclude = "<pocket-context kind=\"team\" by=\"team\" member=\"\" intent=\"conclude\" chain=\"c7\" from=\"Pocket\" agent=\"pocket\" title=\"t\">\nsaid\n</pocket-context>"
        guard let (leadContext, leadWords) = PocketContext.split(conclude) else { return XCTFail("conclude") }
        XCTAssertTrue(leadContext.concludes)
        XCTAssertEqual(leadWords, "")
        XCTAssertNil(TeamAsk.of(context: leadContext, text: leadWords))
        XCTAssertNil(TeamAsk.of(context: PocketContext(kind: "handoff", from: "Codex", agent: "codex", title: "t", body: "b"), text: "x"))
    }

    func testWhatTheReaderSaidToMembersIsOnItsWayUntilAMemberTellsOfIt() {
        let lead = ThreadKey(computer: "pc", store: "store", thread: "c")
        let sent = TeamOutgoing(id: "o1", lead: lead, text: "@前端 开始", at: 1, members: ["前端"], dispatch: "d1", turns: ["前端": 2])
        func memberRoom(status: String, turns: Int, queued: [JSON] = [], asked: String? = "d1") -> [TeamRoom] {
            var told = member("前端", thread: "a", status: status)
            told["turns"] = .integer(Int64(turns))
            told["queued"] = .array(queued)
            if let asked { told["asked"] = ["id": .string(asked), "text": "开始"] }
            return TeamRoom.from(room([told])).map { [$0] } ?? []
        }
        XCTAssertTrue(Team.onItsWay(sent, rooms: memberRoom(status: "running", turns: 2), ops: true))
        XCTAssertTrue(Team.onItsWay(sent, rooms: memberRoom(status: "idle", turns: 3), ops: true))
        XCTAssertFalse(Team.onItsWay(sent, rooms: memberRoom(status: "idle", turns: 2), ops: true))
        XCTAssertTrue(Team.onItsWay(sent, rooms: memberRoom(status: "idle", turns: 2, queued: [["id": "d1", "text": "开始"]]), ops: true))
        XCTAssertFalse(Team.onItsWay(sent, rooms: memberRoom(status: "running", turns: 2, asked: "other"), ops: true))
        XCTAssertTrue(Team.onItsWay(sent, rooms: [], ops: true))
        XCTAssertFalse(Team.onItsWay(sent, rooms: [], ops: false))
        let unknown = TeamOutgoing(id: "o2", lead: lead, text: "@前端 开始", at: 1, members: ["前端"])
        XCTAssertTrue(Team.onItsWay(unknown, rooms: [], ops: true))
        XCTAssertFalse(Team.onItsWay(sent, rooms: TeamRoom.from(room([member("后端", "codex")])).map { [$0] } ?? [], ops: true))
    }
}
