import XCTest
@testable import PocketCore

final class HistoryCacheTests: XCTestCase {
    func testClearingHistoryIsScopedAndKeepsUnsentMaterial() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PocketStore(root: root); removeAfterClosing(store, root: root)
        let a = ThreadKey(computer: "a", store: "store", thread: "one").encoded
        let b = ThreadKey(computer: "ab", store: "store", thread: "one").encoded
        for bucket in ["timeline", "reading", "draft", "edit", "attachmentDraft"] {
            try await store.put("first", bucket: bucket, key: a)
            try await store.put("other", bucket: bucket, key: b)
        }
        try await store.clearHistory(computer: "a")
        let history = try await store.get(String.self, bucket: "timeline", key: a)
        let draft = try await store.get(String.self, bucket: "draft", key: a)
        let edit = try await store.get(String.self, bucket: "edit", key: a)
        let attachment = try await store.get(String.self, bucket: "attachmentDraft", key: a)
        let other = try await store.get(String.self, bucket: "timeline", key: b)
        XCTAssertNil(history); XCTAssertEqual(draft, "first"); XCTAssertEqual(edit, "first")
        XCTAssertEqual(attachment, "first"); XCTAssertEqual(other, "other")
    }
}
