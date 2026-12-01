import XCTest
@testable import PocketCore

final class ReferenceSpansTests: XCTestCase {
    let scope = ReferenceScope(key: ThreadKey(computer: "c", store: "s", thread: "t"), runtime: "r", cwd: "/project")
    let skill: JSON = ["type": "skill", "name": "review", "displayName": "审阅", "path": "/skills/review/SKILL.md"]

    func selected(_ text: String = "😀 ") throws -> ReferenceDraft {
        try ReferenceDraft(text: text).inserting(XCTUnwrap(CatalogReference(skill)), scope: scope)
    }
    func testOnlySelectedSpansGenerateNativeInputsAndOffsetsAreUTF16() throws {
        let chosen = try selected()
        XCTAssertEqual(chosen.text, "😀 审阅 ")
        XCTAssertEqual(chosen.spans.first?.start, 3)
        XCTAssertEqual(chosen.spans.first?.end, 5)
        XCTAssertEqual(chosen.prepared.text, "😀 $review ")
        XCTAssertEqual(chosen.prepared.native, [["type": "skill", "name": "review", "path": "/skills/review/SKILL.md"]])
        XCTAssertTrue(ReferenceDraft(text: "$review 审阅 @plugin").prepared.native.isEmpty)
    }
    func testExplicitEqualTextReplacementRevokesSelectionAndUndoCannotRestoreIt() throws {
        let chosen = try selected("")
        let replaced = chosen.editing(chosen.text, edit: ReferenceTextEdit(start: 0, end: 2, inserted: "审阅"))
        XCTAssertTrue(replaced.spans.isEmpty)
        XCTAssertTrue(replaced.editing("审阅 ", edit: nil).prepared.native.isEmpty)
    }
    func testRepeatedTextDeletionUsesNativeRangeInsteadOfTransferringIdentity() throws {
        let chosen = try selected("审阅 ")
        XCTAssertEqual(chosen.spans.first?.start, 3)
        let deleteSelected = chosen.editing("审阅 ", edit: ReferenceTextEdit(start: 3, end: 6, inserted: ""))
        XCTAssertTrue(deleteSelected.prepared.native.isEmpty)
        let deletePlain = chosen.editing("审阅 ", edit: ReferenceTextEdit(start: 0, end: 3, inserted: ""))
        XCTAssertEqual(deletePlain.spans.first?.start, 0)
        XCTAssertEqual(deletePlain.prepared.native.count, 1)
        XCTAssertTrue(chosen.editing("审阅 ", edit: nil).spans.isEmpty)
    }
    func testTypingAroundReferencePreservesItButInsertionInsideRevokesIt() throws {
        let chosen = try selected("")
        let prefix = chosen.editing("😀审阅 ", edit: ReferenceTextEdit(start: 0, end: 0, inserted: "😀"))
        XCTAssertEqual(prefix.spans.first?.start, 2)
        XCTAssertEqual(prefix.prepared.text, "😀$review ")
        XCTAssertTrue(chosen.editing("审x阅 ", edit: ReferenceTextEdit(start: 1, end: 1, inserted: "x")).spans.isEmpty)
        XCTAssertTrue(chosen.editing("wrong", edit: ReferenceTextEdit(start: 0, end: 0, inserted: "😀")).spans.isEmpty)
    }
    func testConflictingSpansAndMalformedCatalogFlagsNeverAuthorize() throws {
        let chosen = try selected()
        XCTAssertTrue(ReferenceDraft(text: chosen.text, spans: chosen.spans + chosen.spans).prepared.native.isEmpty)
        for fields: [String: JSON] in [["enabled": false], ["installed": "true"], ["supported": .null], ["token": "$other"], ["type": "plugin"], ["name": "bad\nname"]] {
            XCTAssertNil(CatalogReference(skill.merging(fields)))
        }
        XCTAssertNil(CatalogReference(["type": "mention", "name": "plugin"]))
    }
    func testFilesOnlyBecomeWireTextAndNativeInputsAreDeduplicated() throws {
        let file = try XCTUnwrap(CatalogReference(["type": "file", "name": "main.swift", "path": "/project/main.swift"]))
        let first = try selected().inserting(file, scope: scope)
        let second = try first.inserting(XCTUnwrap(CatalogReference(skill)), scope: scope)
        XCTAssertEqual(second.prepared.text, "😀 $review @/project/main.swift $review ")
        XCTAssertEqual(second.prepared.native.count, 1)
    }
    func testCatalogRetainsPartialAndUnsupportedStateWithoutInventingEntries() throws {
        let catalog = try ReferenceCatalog(["data": [skill, ["type": "plugin", "name": "missing-uri"]], "truncated": true, "unsupported": ["plugin/list"]])
        XCTAssertEqual(catalog.entries.count, 1)
        XCTAssertTrue(catalog.truncated)
        XCTAssertEqual(catalog.unsupported, ["plugin/list"])
        XCTAssertThrowsError(try ReferenceCatalog(["unsupported": []]))
        XCTAssertLessThanOrEqual(ReferenceCatalog.query(String(repeating: "文😀", count: 100)).utf8.count, 256)
    }
    func testRevalidationRejectsChangedScopeOrDisabledCatalogAndKeepsFileOutOfNativeInput() async throws {
        let chosen = try selected()
        let prepared = try await chosen.revalidated(scope: scope) { _, _ in try ReferenceCatalog(["data": [self.skill]]) }
        XCTAssertEqual(prepared.native.count, 1)
        do {
            _ = try await chosen.revalidated(scope: scope) { _, _ in try ReferenceCatalog(["data": [], "unsupported": ["skills/list"]]) }
            XCTFail("A removed skill must not send")
        } catch {}
        var changed = scope; changed.runtime = "replacement"
        do { _ = try await chosen.revalidated(scope: changed) { _, _ in XCTFail("Scope must be checked before reading"); return try ReferenceCatalog(["data": []]) }; XCTFail("Foreign scope") } catch {}
    }
}
