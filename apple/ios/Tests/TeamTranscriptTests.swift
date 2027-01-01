import XCTest
import PocketCore
@testable import CodexPocket

/// TeamTranscript.kt: the members' own turns set among the rows of the conversation they are members of.
final class TeamTranscriptTests: XCTestCase {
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

    private func item(_ turn: String, _ id: String, _ type: String, _ text: String) -> TimelineItem {
        if type == "userMessage" {
            return TimelineItem(turnID: turn, raw: ["id": .string(id), "type": "userMessage", "content": .array([["type": "text", "text": .string(text)]])])
        }
        return TimelineItem(turnID: turn, raw: ["id": .string(id), "type": .string(type), "text": .string(text)])
    }

    private func row(_ item: TimelineItem) -> ConversationRow { ConversationRow(items: [item]) }

    private func turn(_ id: String, status: String = "", started: Int64? = nil, completed: Int64? = nil) -> TimelineTurn {
        var info = TimelineTurn(["id": .string(id)], id: id)
        info.status = status
        info.startedAtMilliseconds = started
        info.completedAtMilliseconds = completed
        return info
    }

    private func asked(_ dispatch: String, _ by: String, _ member: String, _ words: String) -> String {
        "<pocket-context kind=\"team\" dispatch=\"\(dispatch)\" by=\"\(by)\" member=\"\(member)\" from=\"x\" agent=\"user\" title=\"修复登录页\">\nYou are 「\(member)」…\n</pocket-context>\n\n\(words)"
    }

    private func chained(_ dispatch: String, _ by: String, _ member: String, _ chain: String, _ depth: Int, _ words: String) -> String {
        "<pocket-context kind=\"team\" dispatch=\"\(dispatch)\" by=\"\(by)\" member=\"\(member)\" from=\"x\" agent=\"user\" title=\"修复登录页\" chain=\"\(chain)\" depth=\"\(depth)\">\nYou are 「\(member)」…\n</pocket-context>\n\n\(words)"
    }

    private func sharedRound(_ entry: TeamEntry) -> Bool? {
        if case .block(_, let round) = entry { return round != nil }
        return nil
    }

    private func latestTail(_ entry: TeamEntry) -> Bool? {
        if case .tail(_, let latest) = entry { return latest }
        return nil
    }

    func testMembersTurnsStandAmongTheLeadsRowsInTheOrderTheyBeganAndTheReadersWordsAreShownOnce() throws {
        let team = try XCTUnwrap(TeamRoom.from(room([member("前端", thread: "a"), member("后端", "codex", thread: "b"), member("评审")])))
        let own = ThreadKey(computer: "pc", store: "claude-store", thread: "a")
        let back = ThreadKey(computer: "pc", store: "store", thread: "b")
        let leadKey = ThreadKey(computer: "pc", store: "store", thread: "c")
        let frontRows = [
            row(item("fa", "u", "userMessage", asked("d1", "user", "前端", "@前端 @后端 开始"))),
            row(item("fa", "m", "agentMessage", "页面好了")),
            row(item("fb", "u", "userMessage", asked("d2", "后端", "前端", "「后端」 asks you:\n@前端 接一下"))),
            row(item("fb", "m", "agentMessage", "接好了")),
        ]
        let backRows = [
            row(item("ba", "u", "userMessage", asked("d1", "user", "后端", "@前端 @后端 开始"))),
            row(item("ba", "m", "agentMessage", "接口好了")),
        ]
        var ownTimeline = Timeline()
        ownTimeline.turns["fa"] = turn("fa", started: 2_000)
        ownTimeline.turns["fb"] = turn("fb")
        ownTimeline.activeTurn = "fb"
        var backTimeline = Timeline()
        backTimeline.turns["ba"] = turn("ba", started: 2_500)
        backTimeline.completedTurns = ["ba"]
        let blocks = TeamTranscript.blocks(room: team, computerId: "pc", timelines: [own: ownTimeline, back: backTimeline], rows: [own: frontRows, back: backRows])
        XCTAssertEqual(blocks.map { "\($0.member.name)|\($0.turn)" }, ["前端|fa", "后端|ba", "前端|fb"])
        XCTAssertEqual(blocks.map(\.leads), [true, false, false])
        XCTAssertEqual(blocks.map(\.askedBy), [nil, nil, "后端"])
        XCTAssertEqual(blocks[0].ask?.text, "@前端 @后端 开始")
        XCTAssertEqual(blocks[0].said?.id, frontRows[0].id)
        XCTAssertEqual(blocks.map { $0.rows.map { $0.items.first?.text ?? "" } }, [["页面好了"], ["接口好了"], ["接好了"]])
        XCTAssertEqual(blocks.map(\.running), [false, false, true])
        XCTAssertTrue(blocks.allSatisfy { !$0.unanswered })
        // Stopped before it answered, a turn says so; one that answered before it was stopped has its answer to show.
        var stoppedTimeline = Timeline()
        stoppedTimeline.turns["fa"] = turn("fa", status: "interrupted", started: 5)
        stoppedTimeline.turns["fb"] = turn("fb", status: "interrupted", started: 6)
        stoppedTimeline.completedTurns = ["fa", "fb"]
        let stopped = TeamTranscript.blocks(room: team, computerId: "pc", timelines: [own: stoppedTimeline], rows: [own: Array(frontRows.prefix(3))])
        XCTAssertEqual(stopped.map(\.status), ["interrupted", "interrupted"])
        XCTAssertEqual(stopped.map(\.unanswered), [false, true])

        // The lead's two turns began at 1s and 3s: the members' turns of 2s and 2.5s stand between them, the one at work after.
        let leadRows = [row(item("l1", "u", "userMessage", "先看看")), row(item("l1", "m", "agentMessage", "看过了")), row(item("l2", "u", "userMessage", "然后呢"))]
        var leadTimeline = Timeline()
        leadTimeline.turns["l1"] = turn("l1", started: 1_000)
        leadTimeline.turns["l2"] = turn("l2", started: 3_000)
        let merged = TeamTranscript.merge(rows: leadRows, lead: leadTimeline, blocks: blocks)
        // What the reader said to two members is one round: it has a head where it parts and, both having ended, a tail where it comes together.
        XCTAssertEqual(merged.map(\.key), [leadRows[0].id, leadRows[1].id, "team-round:d1", blocks[0].key, blocks[1].key, "team-round-end:d1", leadRows[2].id, blocks[2].key])
        XCTAssertEqual(merged.count, Set(merged.map(\.key)).count)
        XCTAssertEqual(merged.compactMap(sharedRound), [true, true, false])
        XCTAssertEqual(merged.compactMap(latestTail), [false])
        XCTAssertEqual(TeamTranscript.merge(rows: leadRows, lead: leadTimeline, blocks: []).map(\.key), leadRows.map(\.id))
        // A turn begun directly in a member's own conversation is the member's too, with its words as they were written.
        let alone = TeamTranscript.blocks(room: team, computerId: "pc", timelines: [own: Timeline()], rows: [own: [row(item("fx", "u", "userMessage", "单独说一句"))]])
        XCTAssertEqual(alone.map { $0.ask == nil }, [true])
        XCTAssertEqual(alone.first?.rows.count, 1)
        XCTAssertNil(alone.first?.said)

        // What was just said to members is shown until one of their turns tells of it.
        let sent = TeamOutgoing(id: "o1", lead: leadKey, text: "@前端 @后端 开始", at: 1_900, members: ["前端", "后端"], dispatch: "d1")
        let waiting = TeamOutgoing(id: "o2", lead: leadKey, text: "@评审 看一下", at: 9_000, members: ["评审"])
        XCTAssertEqual(TeamTranscript.unsent([sent, waiting], lead: leadKey, blocks: blocks).map(\.id), ["o2"])
        var unknown = sent
        unknown.dispatch = nil
        XCTAssertEqual(TeamTranscript.unsent([unknown], lead: leadKey, blocks: blocks).map(\.id), [])
        XCTAssertEqual(TeamTranscript.unsent([waiting], lead: own, blocks: blocks).map(\.id), [])
    }

    func testAllThatCameOfOneThingSaidIsOneRoundWithAHeadAndATail() throws {
        let team = try XCTUnwrap(TeamRoom.from(room([member("前端", thread: "a"), member("后端", "codex", thread: "b"), member("评审")])))
        let own = ThreadKey(computer: "pc", store: "claude-store", thread: "a")
        let back = ThreadKey(computer: "pc", store: "store", thread: "b")
        // The reader asks 前端; 前端 asks 后端 along the way; later the reader asks 前端 something else.
        let frontRows = [
            row(item("fa", "u", "userMessage", chained("d1", "user", "前端", "c1", 0, "@前端 做登录"))),
            row(item("fa", "m", "agentMessage", "页面好了\n\n@后端 出接口")),
            row(item("fc", "u", "userMessage", chained("d3", "user", "前端", "c2", 0, "@前端 改颜色"))),
            row(item("fc", "m", "agentMessage", "改了")),
        ]
        let backRows = [
            row(item("ba", "u", "userMessage", chained("d2", "前端", "后端", "c1", 1, "「前端」 asks you:\n@后端 出接口"))),
            row(item("ba", "m", "agentMessage", "接口好了")),
        ]
        func timelines(_ backDone: Bool) -> [ThreadKey: Timeline] {
            var front = Timeline()
            front.turns["fa"] = turn("fa", status: "completed", started: 1_000, completed: 31_000)
            front.turns["fc"] = turn("fc", status: "completed", started: 90_000, completed: 95_000)
            front.completedTurns = ["fa", "fc"]
            var rear = Timeline()
            rear.turns["ba"] = turn("ba", status: backDone ? "completed" : "inProgress", started: 32_000, completed: backDone ? 62_000 : nil)
            if backDone { rear.completedTurns = ["ba"] } else { rear.activeTurn = "ba" }
            return [own: front, back: rear]
        }
        let rows = [own: frontRows, back: backRows]
        let running = TeamTranscript.blocks(room: team, computerId: "pc", timelines: timelines(false), rows: rows)
        XCTAssertEqual(running.map(\.round), ["c1", "c1", "c2"])
        XCTAssertEqual(running.map { $0.ask?.depth }, [0, 1, 0])
        XCTAssertEqual(running[0].elapsedMs, 30_000)
        XCTAssertNil(running[1].elapsedMs)
        let rounds = TeamTranscript.rounds(running)
        XCTAssertEqual(Set(rounds.keys), ["c1", "c2"])
        let first = try XCTUnwrap(rounds["c1"])
        XCTAssertTrue(first.shared && first.running)
        XCTAssertEqual(first.members.map(\.name), ["前端", "后端"])
        XCTAssertEqual(first.working, ["后端"])
        XCTAssertEqual(first.by, "user")
        XCTAssertEqual(first.said?.id, frontRows[0].id)
        XCTAssertNil(first.elapsedMs)
        XCTAssertEqual(rounds["c2"]?.shared, false)
        // Under way, a round has no tail; the turn a member asked of another is nested under the one that asked.
        let under = TeamTranscript.merge(rows: [], lead: Timeline(), blocks: running)
        XCTAssertEqual(under.map(\.key), ["team-round:c1", running[0].key, running[1].key, running[2].key, "team-round-end:c2"])
        // The head is not a turn; 前端's turn was asked of by the reader, and 后端's was asked of by 前端 inside the round.
        XCTAssertEqual(under.map(\.nested), [false, false, true, false, false])
        // Over, it has one, which says how long all of it took; the round of one that follows has a tail only because nothing follows it.
        let done = TeamTranscript.blocks(room: team, computerId: "pc", timelines: timelines(true), rows: rows)
        let over = TeamTranscript.merge(rows: [], lead: Timeline(), blocks: done)
        XCTAssertEqual(over.map(\.key), ["team-round:c1", done[0].key, done[1].key, "team-round-end:c1", done[2].key, "team-round-end:c2"])
        XCTAssertEqual(over.compactMap(latestTail), [false, true])
        XCTAssertEqual(TeamTranscript.rounds(done)["c1"]?.elapsedMs, 61_000)
        let later = row(item("x", "u", "userMessage", "后来"))
        var laterTimeline = Timeline()
        laterTimeline.turns["x"] = turn("x", started: 99_000)
        XCTAssertEqual(TeamTranscript.merge(rows: [later], lead: laterTimeline, blocks: Array(done.dropFirst(2))).map(\.key), [done[2].key, later.id])
        // Folded away by the reader, a round is its head alone.
        XCTAssertEqual(TeamTranscript.merge(rows: [], lead: Timeline(), blocks: done, shut: ["c1"]).map(\.key), ["team-round:c1", done[2].key, "team-round-end:c2"])
        // A member the computer says is at work for the round, with no turn of its own read yet, is one of the round.
        var waiting = member("评审", thread: "r", status: "starting")
        waiting["asked"] = ["id": "d9", "by": "后端", "text": "看一下", "at": 5, "chain": "c1"]
        let busy = try XCTUnwrap(TeamRoom.from(room([member("前端", thread: "a"), member("后端", "codex", thread: "b"), waiting])))
        let waited = TeamTranscript.rounds(done, room: busy)["c1"]
        XCTAssertEqual(waited?.pending.map(\.name), ["评审"])
        XCTAssertEqual(waited?.running, true)
        XCTAssertEqual(waited?.members.map(\.name), ["前端", "后端", "评审"])
        // A failed or stopped turn is named where the round ends.
        let broken = done.map { block -> TeamBlock in
            if block.member.name == "后端" { var copy = block; copy.status = "failed"; return copy }
            return block
        }
        XCTAssertEqual(TeamTranscript.rounds(broken)["c1"]?.failed, ["后端"])
    }
}
