import XCTest
@testable import PocketCore

final class HistoryMediaTests: XCTestCase {
    private let child = Chat(key: ThreadKey(computer: "pc", store: "s", thread: "child"), runtimeID: "live", raw: [:])

    private func gallery(_ ids: [String], call: String = "call") -> TimelineItem {
        let images: [JSON] = ids.map { id in
            ["type": "image", "status": "ready", "mediaId": .string(id), "runtimeId": "history:s", "threadId": "child"]
        }
        return TimelineItem(turnID: "t", raw: ["type": "functionCallOutput", "id": .string(call), "toolOutputBlocks": .array(images)])
    }

    func testExpiredSecondPictureStartsAgainWithItsOwnFreshBytes() async throws {
        let item = gallery(["a", "b", "c"]), fresh = gallery(["d", "e", "f"])
        let wire = ScriptedTransport([
            ["mediaId": "b", "status": "ready", "offset": 0, "size": 2, "data": "QQ==", "eof": false],
            ["mediaId": "b", "status": "expired"],
            ["thread": ["id": "child"], "data": [], "nextCursor": "older"],
            ["thread": ["id": "child"], "data": [["id": "t", "items": .array([fresh.raw])]]],
            ["mediaId": "e", "status": "ready", "offset": 0, "size": 2, "data": "QkM=", "eof": true]
        ])
        let bytes = try await HistoryMedia.read(item.media[1], in: item, chat: child, transport: wire, nativePaging: false)
        XCTAssertEqual(bytes, Data("BC".utf8))
        let requests = await wire.requests()
        XCTAssertEqual(requests.map(\.method), ["thread/media/read", "thread/media/read", "threads/history/read", "threads/history/read", "thread/media/read"])
        XCTAssertEqual(requests[3].params["cursor"], "older")
        XCTAssertEqual(requests.last?.params["mediaId"], "e")
        XCTAssertEqual(requests.last?.params["itemId"], "call")
        XCTAssertEqual(requests.last?.params["runtimeId"], "history:s")
        XCTAssertEqual(requests.last?.params["offset"], 0)
    }

    func testAmbiguousReplacementNeverReadsASiblingOrAnotherCall() async throws {
        let item = gallery(["a", "b", "c"])
        for other in [gallery(["d", "f"]), gallery(["d", "e", "f"], call: "different")] {
            let wire = ScriptedTransport([
                ["mediaId": "b", "status": "expired"],
                ["thread": ["id": "child"], "data": [["id": "t", "items": .array([other.raw])]]]
            ])
            do {
                _ = try await HistoryMedia.read(item.media[1], in: item, chat: child, transport: wire, nativePaging: false)
                XCTFail("Ambiguous image was served")
            } catch { }
            let calls = await wire.requests()
            XCTAssertEqual(calls.map(\.method), ["thread/media/read", "threads/history/read"])
        }
    }
}
