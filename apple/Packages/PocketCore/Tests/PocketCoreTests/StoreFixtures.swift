import XCTest
@testable import PocketCore

extension XCTestCase {
    func removeAfterClosing(_ stores: PocketStore..., root: URL) {
        addTeardownBlock {
            for store in stores { try await store.close() }
            try FileManager.default.removeItem(at: root)
        }
    }
}
