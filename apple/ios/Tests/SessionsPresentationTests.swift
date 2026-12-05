import XCTest
import PocketCore
@testable import CodexPocket

final class SessionsPresentationTests: XCTestCase {
    func testFoldingKeepsTheSameHeaderAndEachLazyIdentityOwnsExactlyOneRow() {
        let first = chat("a", path: "/Pocket", updated: 20), second = chat("b", path: "/Notes", updated: 10)
        let groups = SessionsPresentation.groups([first, second], project: nil, search: "", archived: false, pinned: [], pending: [])
        let expanded = SessionsPresentation.directoryRows(groups, collapsed: [])
        XCTAssertEqual(expanded.map(\.id), ["group:" + groups[0].id, "chat:" + first.id, "group:" + groups[1].id, "chat:" + second.id])
        XCTAssertEqual(Set(expanded.map(\.id)).count, 4)
        let folded = SessionsPresentation.directoryRows(groups, collapsed: [groups[0].id])
        XCTAssertEqual(folded.map(\.id), ["group:" + groups[0].id, "group:" + groups[1].id, "chat:" + second.id])
        XCTAssertEqual(SessionsPresentation.directoryRows(groups, collapsed: []).map(\.id), expanded.map(\.id))
    }
    func testDirectoryGroupsUseExactHostPathAndKeepNewestFirst() {
        let older = chat("older", path: "D:\\work", updated: 1_700_000_000)
        let newer = chat("newer", path: "D:\\work", updated: 1_700_000_100_000)
        let other = chat("other", path: "D:\\work", updated: 1_700_000_200, computer: "other")
        let groups = SessionsPresentation.groups([older, other, newer], project: nil, search: "", archived: false, pinned: [], pending: [])
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].chats.map(\.id), [other.id])
        XCTAssertEqual(groups[1].chats.map(\.id), [newer.id, older.id])
        XCTAssertEqual(groups[1].title, "work")
    }

    func testFilteringWorksForCachedDirectoryAndNeverShowsArchivedOrChildRows() {
        let first = chat("a", path: "D:\\work", updated: 10)
        var archived = chat("b", path: "D:\\work", updated: 20); archived.raw["archived"] = true
        var child = chat("c", path: "D:\\work", updated: 30); child.raw["isSubagent"] = true
        XCTAssertEqual(SessionsPresentation.filtered([first, archived, child], computer: "host", project: nil, search: "WORK", archived: false).map(\.id), [first.id])
    }

    func testProjectSelectionKeepsRunningPinnedAndRecentMutuallyExclusive() {
        var running = chat("run", path: "/work", updated: 1); running.raw["status"] = "inProgress"
        let pinned = chat("pin", path: "/work", updated: 2)
        let recent = chat("recent", path: "/work", updated: 3)
        let groups = SessionsPresentation.groups([recent, pinned, running], project: SessionsProject(running), search: "", archived: false, pinned: [running.id, pinned.id], pending: [])
        XCTAssertEqual(groups.map(\.title), ["运行中", "置顶", "最近"])
        XCTAssertEqual(groups.flatMap(\.chats).count, 3)
    }

    func testPreviewRejectsProtocolAndUnwrapsUserRequest() {
        XCTAssertEqual(SessionsPresentation.preview("{\"method\":\"secret\"}"), "")
        XCTAssertEqual(SessionsPresentation.preview("<environment_context>secret</environment_context>"), "")
        XCTAssertEqual(SessionsPresentation.preview("# Files mentioned by the user:\n## main.swift: /work/main.swift\n## My request:\nMake it readable"), "Make it readable")
        XCTAssertEqual(SessionsPresentation.preview("A\n normal   sentence"), "A normal sentence")
    }

    func testRelativeTimeUsesLocalCalendarDay() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = Date(timeIntervalSince1970: 1_796_400_000)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
        XCTAssertEqual(SessionsPresentation.relativeTime(yesterday.timeIntervalSince1970 * 1000, now: now, calendar: calendar), "昨天")
        XCTAssertNil(SessionsPresentation.relativeTime(now.timeIntervalSince1970 * 1000 + 1, now: now, calendar: calendar))
    }

    private func chat(_ id: String, path: String, updated: Int64, computer: String = "host") -> Chat {
        Chat(key: ThreadKey(computer: computer, store: "store", thread: id), runtimeID: "runtime", raw: ["name": .string(id), "cwd": .string(path), "updatedAt": .integer(updated)])
    }
}
