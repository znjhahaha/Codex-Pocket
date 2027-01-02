import XCTest
@testable import PocketCore

/// Port of Android `AgentHistory.kt`: sessions the other agents keep of their own, as the computer lists them and as the
/// import screen filters them.
final class AgentHistoryTests: XCTestCase {
    private let now: Int64 = 1_800_000_000

    private func session(_ id: String, cwd: String = "/work/a", title: String = "", updatedAt: Int64 = 0, threadId: String? = nil,
                         team: String? = nil, member: String? = nil) -> AgentSession {
        AgentSession(sessionId: id, cwd: cwd, title: title, updatedAt: updatedAt, threadId: threadId, team: team, member: member)
    }

    // MARK: Reading what the computer lists

    func testSessionNeedsIdAndFolderAndCleansWhatItSays() {
        let raw: JSON = ["sessionId": " s1 ", "cwd": " /work/a ", "title": " 修复\t登录\n问题 ", "updatedAt": 1_700_000_000,
                         "threadId": " t1 ", "team": "  ", "member": " m1 "]
        let parsed = AgentSession(json: raw)
        XCTAssertEqual(parsed?.sessionId, "s1")
        XCTAssertEqual(parsed?.cwd, "/work/a")
        XCTAssertEqual(parsed?.title, "修复 登录 问题")
        XCTAssertEqual(parsed?.updatedAt, 1_700_000_000)
        XCTAssertEqual(parsed?.threadId, " t1 ")
        XCTAssertNil(parsed?.team)
        XCTAssertEqual(parsed?.member, " m1 ")
        XCTAssertEqual(parsed?.here, true)

        let plain = AgentSession(json: ["sessionId": "s2", "cwd": "/work/a", "updatedAt": -5])
        XCTAssertEqual(plain?.title, "")
        XCTAssertEqual(plain?.updatedAt, 0)
        XCTAssertEqual(plain?.here, false)
        XCTAssertNil(plain?.threadId)

        XCTAssertNil(AgentSession(json: ["sessionId": "  ", "cwd": "/work/a"]))
        XCTAssertNil(AgentSession(json: ["sessionId": "s3", "cwd": ""]))
        XCTAssertNil(AgentSession(json: ["cwd": "/work/a"]))
        XCTAssertNil(AgentSession(json: .string("nope")))
        XCTAssertNil(AgentSession(json: nil))
    }

    func testPageKeepsEachSessionOnceAndReadsWhereTheNextBegins() {
        let raw: JSON = [
            "data": [
                ["sessionId": "a", "cwd": "/work/a", "title": "一", "updatedAt": 3],
                ["sessionId": "b", "cwd": "/work/a", "title": "二", "updatedAt": 2],
                ["sessionId": "a", "cwd": "/work/a", "title": "重复", "updatedAt": 1],
                ["cwd": "/work/a"],
                "junk",
            ],
            "nextCursor": "cursor-2",
            "configStoreId": "store-1",
        ]
        let page = AgentSessionPage(agent: "claude", raw: raw)
        XCTAssertEqual(page?.agent, "claude")
        XCTAssertEqual(page?.sessions.map(\.sessionId), ["a", "b"])
        XCTAssertEqual(page?.sessions.first?.title, "一")
        XCTAssertEqual(page?.next, "cursor-2")
        XCTAssertEqual(page?.store, "store-1")

        let last = AgentSessionPage(agent: "claude", raw: ["data": [], "nextCursor": "  "])
        XCTAssertEqual(last?.sessions.count, 0)
        XCTAssertNil(last?.next)
        XCTAssertEqual(last?.store, "")
        XCTAssertNil(AgentSessionPage(agent: "claude", raw: .array([])))
    }

    // MARK: Cleaning

    func testTitleIsOneLineAtMost1024CharactersAndNoneWhenEmpty() {
        XCTAssertEqual(AgentHistory.title("  修复\t登录\n问题\u{0001} "), "修复 登录 问题")
        XCTAssertEqual(AgentHistory.title("a\r\nb"), "a b")
        XCTAssertNil(AgentHistory.title(" \n\t "))
        XCTAssertNil(AgentHistory.title(""))
        let long = String(repeating: "字", count: 2000)
        XCTAssertEqual(AgentHistory.title(long)?.count, 1024)
        // A title whose 1024th character is followed by spaces is trimmed after cutting.
        let padded = String(repeating: "a", count: 1024) + "   tail"
        XCTAssertEqual(AgentHistory.title(padded), String(repeating: "a", count: 1024))
    }

    func testPlaceReadsAFolderAsOneName() {
        XCTAssertEqual(AgentHistory.place("C:\\Users\\Me\\Proj\\"), "c:/users/me/proj")
        XCTAssertEqual(AgentHistory.place("/Work/A/"), "/work/a")
        XCTAssertEqual(AgentHistory.place("/Work/A"), "/work/a")
        XCTAssertEqual(AgentHistory.place("/"), "")
        XCTAssertEqual(AgentHistory.place(""), "")
    }

    // MARK: Filtering

    func testShownLeavesWhatTheFiltersAskForNewestFirst() {
        let all = [
            session("old", cwd: "/work/a", title: "旧任务", updatedAt: now - 40 * 86_400),
            session("week", cwd: "/work/a", title: "Fix Login", updatedAt: now - 3 * 86_400),
            session("today", cwd: "/Work/A/", title: "今天", updatedAt: now - 3600),
            session("here", cwd: "/work/a", title: "已在", updatedAt: now - 60, threadId: "t"),
            session("other", cwd: "/work/b", title: "修复 Login", updatedAt: now - 120),
            session("same", cwd: "/work/b", title: "同一时刻", updatedAt: now - 120),
        ]
        XCTAssertEqual(AgentHistory.shown(all, span: .all, now: now).map(\.sessionId), ["here", "other", "same", "today", "week", "old"])
        XCTAssertEqual(AgentHistory.shown(all, span: .all, here: true, now: now).map(\.sessionId), ["here", "other", "same", "today", "week", "old"])
        XCTAssertEqual(AgentHistory.shown(all, span: .today, here: true, now: now).map(\.sessionId), ["here", "other", "same", "today"])
        XCTAssertEqual(AgentHistory.shown(all, span: .week, here: true, now: now).map(\.sessionId), ["here", "other", "same", "today", "week"])
        XCTAssertEqual(AgentHistory.shown(all, cwd: "/WORK/a", span: .all, now: now).map(\.sessionId), ["today", "week", "old"])
        XCTAssertEqual(AgentHistory.shown(all, span: .all, query: " login ", now: now).map(\.sessionId), ["other", "week"])
        XCTAssertEqual(AgentHistory.shown(all, span: .all, query: "work/b", now: now).map(\.sessionId), ["other", "same"])
        XCTAssertEqual(AgentHistory.shown(all, cwd: "/work/a", span: .week, query: "今天", now: now).map(\.sessionId), ["today"])
        XCTAssertEqual(AgentHistory.shown(all, cwd: "/nowhere", span: .all, now: now), [])
    }

    func testShownKeepsTheOrderGivenForSessionsChangedAtTheSameTime() {
        let all = [
            session("first", updatedAt: 100),
            session("second", updatedAt: 100),
            session("third", updatedAt: 100),
        ]
        XCTAssertEqual(AgentHistory.shown(all, now: now).map(\.sessionId), ["first", "second", "third"])
    }

    // MARK: Projects

    func testProjectsRankBySessionsThenByLatestAndKeepTheFirstSpelling() {
        let all = [
            session("a1", cwd: "C:\\Work\\Alpha", updatedAt: 10),
            session("b1", cwd: "/work/beta", updatedAt: 50),
            session("a2", cwd: "c:/work/alpha/", updatedAt: 90),
            session("c1", cwd: "/work/gamma", updatedAt: 50),
            session("c2", cwd: "/work/gamma/", updatedAt: 20),
        ]
        // Alpha has two sessions and the latest change; gamma and beta each have one, and gamma's tie on 50 comes after beta.
        XCTAssertEqual(AgentHistory.projects(all), ["C:\\Work\\Alpha", "/work/gamma", "/work/beta"])

        let tied = [
            session("x", cwd: "/work/x", updatedAt: 5),
            session("y", cwd: "/work/y", updatedAt: 5),
        ]
        XCTAssertEqual(AgentHistory.projects(tied), ["/work/x", "/work/y"])
        XCTAssertEqual(AgentHistory.projects([]), [])
    }
}
