import XCTest
@testable import PocketCore

private actor ProjectScript {
    var replies: [JSON]
    var calls: [WireAction] = []
    var fail: String?
    init(_ replies: [JSON], fail: String? = nil) { self.replies = replies; self.fail = fail }
    func call(_ method: String, _ params: JSON) throws -> JSON {
        calls.append(WireAction(method, params))
        if method == fail { throw PocketError.uncertain("retained-command") }
        guard !replies.isEmpty else { throw PocketError.protocolFailure("unexpected_request") }
        return replies.removeFirst()
    }
    func recorded() -> [WireAction] { calls }
}

final class ProjectCreationTests: XCTestCase {
    private let runtime = Runtime(["id": "r", "capabilities": ["thread/start", "thread/name/set", "project/list", "project/read", "project/create", "fs/createDirectory"], "capabilityFields": ["thread/start": ["projectId"]]])
    private func create(_ script: ProjectScript, directory: String = "D:/Work", project: String? = nil, register: Bool = true, makeDirectory: Bool = true) async throws -> JSON {
        try await ProjectCreation.create(runtime: runtime, directory: directory, project: project, register: register, makeDirectory: makeDirectory,
            read: { try await script.call($0, $1) }, write: { try await script.call($0, $1) })
    }
    func testPathComparisonKeepsUnixCaseAndNormalizesWindowsAliases() {
        XCTAssertEqual(ProjectCreation.pathKey(#"\\?\UNC\SERVER\share\work\"#), "//server/share/work")
        XCTAssertEqual(ProjectCreation.pathKey(#"\\?\D:\Work\"#), "d:/work")
        XCTAssertNotEqual(ProjectCreation.pathKey("/Users/Me"), ProjectCreation.pathKey("/Users/me"))
        XCTAssertEqual(ProjectCreation.pathKey("/"), "/")
    }
    func testExistingProjectOnLaterPageSkipsDirectoryAndProjectWrites() async throws {
        let script = ProjectScript([
            ["data": [], "nextCursor": "next"], ["data": [["id": "p", "roots": [["path": "d:/work"]]]]],
            ["thread": ["id": "t"]], [:], ["thread": ["id": "t", "projectId": "p"]]
        ])
        let result = try await create(script)
        XCTAssertEqual(result["id"], "t")
        let calls = await script.recorded()
        XCTAssertEqual(calls.map(\.method), ["project/list", "project/list", "thread/start", "thread/name/set", "thread/read"])
        XCTAssertEqual(calls[2].params["cwd"], "D:/Work")
        XCTAssertEqual(calls[2].params["projectId"], "p")
    }
    func testNewProjectIsReadBackBeforeStartingConversation() async throws {
        let script = ProjectScript([["data": []], [:], ["project": ["id": "p"]], ["project": ["id": "p", "roots": [["path": "D:/Work"]]]], ["thread": ["id": "t"]], [:], ["thread": ["id": "t", "projectId": "p"]]])
        _ = try await create(script)
        let calls = await script.recorded()
        XCTAssertEqual(calls.map(\.method), ["project/list", "fs/createDirectory", "project/create", "project/read", "thread/start", "thread/name/set", "thread/read"])
        XCTAssertEqual(calls[1].params["recursive"], false)
        XCTAssertFalse(calls[2].params["idempotencyKey"].string.isEmpty)
    }
    func testMismatchedProjectReadbackStopsBeforeThreadStart() async throws {
        let script = ProjectScript([["data": []], [:], ["project": ["id": "p"]], ["project": ["id": "p", "roots": [["path": "D:/Elsewhere"]]]]])
        do { _ = try await create(script); XCTFail("wrong project root accepted") } catch {}
        let calls = await script.recorded()
        XCTAssertFalse(calls.contains { $0.method == "thread/start" })
    }
    func testUncertainDirectoryCreationIsNeverRetriedOrFollowedByProjectWrite() async throws {
        let script = ProjectScript([["data": []]], fail: "fs/createDirectory")
        do { _ = try await create(script); XCTFail("uncertain write accepted") } catch PocketError.uncertain(let id) { XCTAssertEqual(id, "retained-command") }
        let calls = await script.recorded()
        XCTAssertEqual(calls.map(\.method), ["project/list", "fs/createDirectory"])
    }
    func testOrdinaryConversationKeepsOriginalContract() async throws {
        let script = ProjectScript([["thread": ["id": "t"]], ["thread": ["id": "t"]]])
        _ = try await create(script, directory: "", register: false, makeDirectory: false)
        let calls = await script.recorded()
        XCTAssertEqual(calls.map(\.method), ["thread/start", "thread/read"])
        XCTAssertTrue(calls[0].params.object.isEmpty)
    }
}
