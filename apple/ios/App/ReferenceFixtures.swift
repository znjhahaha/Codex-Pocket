#if DEBUG
import Foundation
import PocketCore

/// Opt-in, in-memory catalog and receipt fixture. No transport is created or contacted.
@MainActor final class ReferenceFixture {
    var catalog: JSON = ["data": [
        ["type": "file", "name": "README.md", "path": "/Users/pocket/Projects/Pocket/README.md"],
        ["type": "skill", "name": "review", "displayName": "代码审阅", "path": "/skills/review/SKILL.md", "description": "检查代码中的行为与边界"],
        ["type": "mention", "name": "browser", "displayName": "浏览器", "path": "plugin://fixture/browser"]
    ], "truncated": false, "unsupported": []]
    var receipt: JSON = ["status": "accepted"]
    var reads: [JSON] = []
    var writes: [JSON] = []
    var onRead: ((JSON) async throws -> Void)?
    func directories(path: String?) -> JSON {
        ["entries": path == nil ? [["kind": "directory", "name": "Sources", "path": "/Users/pocket/Projects/Pocket/Sources"]] : []]
    }
    func read(_ params: JSON) async throws -> JSON {
        reads.append(params)
        try await onRead?(params)
        let query = params["query"].string.lowercased()
        let entries: [JSON] = params["path"].isNull ? catalog["data"].array : [["type": "file", "name": "App.swift", "path": "/Users/pocket/Projects/Pocket/Sources/App.swift"]]
        return catalog.merging(["data": .array(entries.filter {
            query.isEmpty || $0["name"].string.lowercased().contains(query) || $0["path"].string.lowercased().contains(query) || $0["displayName"].string.contains(query)
        })])
    }
    func write(_ method: String, params: JSON, commandID: String) throws -> JSON {
        guard method == "codex/request", ["turn/start", "turn/steer", "thread/queue/add"].contains(params["method"].string) else { throw DefiniteRejection(code: "unsupported") }
        writes.append(params)
        return receipt
    }
}

extension PocketModel {
    func installReferenceFixtureIfRequested() {
        guard testFixture, ProcessInfo.processInfo.arguments.contains("--reference-fixture"), referenceFixture == nil else { return }
        let fixture = ReferenceFixture()
        if ProcessInfo.processInfo.arguments.contains("--reference-partial") { fixture.catalog["truncated"] = true; fixture.catalog["unsupported"] = ["plugin/list"]; fixture.catalog["data"] = .array(fixture.catalog["data"].array.filter { $0["type"] != "mention" }) }
        if ProcessInfo.processInfo.arguments.contains("--reference-unknown") { fixture.receipt = ["status": "unknown"] }
        referenceFixture = fixture
        capabilities.formUnion(["references/list", "workspace/list"])
    }
}
#endif
