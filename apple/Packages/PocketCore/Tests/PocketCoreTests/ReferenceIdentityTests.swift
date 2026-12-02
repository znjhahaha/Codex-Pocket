import XCTest
@testable import PocketCore

final class ReferenceIdentityTests: XCTestCase {
    func testLookalikePathsRemainDistinctBrokerIdentities() async throws {
        let scope = ReferenceScope(key: ThreadKey(computer: "c", store: "s", thread: "t"), runtime: "r", cwd: "/project")
        let composed: JSON = ["type": "skill", "name": "review", "path": "/caf\u{e9}/SKILL.md"]
        let decomposed = composed.merging(["path": "/cafe\u{301}/SKILL.md"])
        let both = try ReferenceCatalog(["data": [composed, decomposed]])
        XCTAssertEqual(both.entries.count, 2)
        let chosen = try ReferenceDraft().inserting(XCTUnwrap(CatalogReference(composed)), scope: scope)
        let two = try chosen.inserting(XCTUnwrap(CatalogReference(decomposed)), scope: scope)
        XCTAssertEqual(two.prepared.native.count, 2)
        let replacement = try ReferenceCatalog(["data": [decomposed]])
        do {
            _ = try await chosen.revalidated(scope: scope) { _, _ in replacement }
            XCTFail("The selected path no longer exists")
        } catch PocketError.unavailable(_) {}
    }
}
