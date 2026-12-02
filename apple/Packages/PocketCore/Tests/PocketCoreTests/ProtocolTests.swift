import XCTest
@testable import PocketCore

final class ProtocolTests: XCTestCase {
    func testLeavingPlanAndFastIsExplicitWithoutInventingUnknownDefaults() {
        XCTAssertNil(SendSettings().fields["collaborationMode"])
        XCTAssertNil(SendSettings().fields["serviceTier"])
        var settings = SendSettings.parse(["model": "m", "effort": .null, "collaborationMode": ["mode": "plan", "settings": ["model": "m"]], "serviceTier": "fast"])
        settings.plan = false; settings.fast = false
        XCTAssertEqual(settings.fields["collaborationMode"]?["mode"], "default")
        XCTAssertEqual(settings.fields["serviceTier"], .null)
        XCTAssertEqual(settings.fields["effort"], .null)
    }
    func testPairingRejectsExpiredAndUnpinnedRoutes() throws {
        var code: JSON = ["v": 1, "expiresAt": 200, "relayUrl": "wss://relay.example", "room": "room", "phoneToken": "phone-token", "certificateSha256": .string(String(repeating: "a", count: 64)), "pairingToken": "one-time", "computerName": "Mac"]
        XCTAssertEqual(try PairingCode(text: code.encoded(), now: 100).config["room"].string, "room")
        XCTAssertThrowsError(try PairingCode(text: code.encoded(), now: 201))
        code["relayUrl"] = "ws://relay.example"
        XCTAssertThrowsError(try PairingCode(text: code.encoded(), now: 100))
        code["relayUrl"] = "wss://user:secret@relay.example"
        XCTAssertThrowsError(try PairingCode(text: code.encoded(), now: 100))
        code["relayUrl"] = "wss://relay.example"
        code["certificateSha256"] = "bad"
        XCTAssertThrowsError(try PairingCode(text: code.encoded(), now: 100))
    }

    func testCompositeIdentityCannotCollideAcrossAccounts() {
        XCTAssertNotEqual(ThreadKey(computer: "a", store: "b", thread: "c"), ThreadKey(computer: "a", store: "bc", thread: ""))
        XCTAssertNotEqual(ThreadKey(computer: "a", store: "b", thread: "c").encoded, ThreadKey(computer: "a", store: "other", thread: "c").encoded)
    }

    func testEventGapDoesNotAppendUnverifiedText() throws {
        var timeline = Timeline()
        let first: JSON = ["epoch": "e", "sequence": 1, "event": ["method": "item/agentMessage/delta", "params": ["threadId": "t", "turnId": "turn", "itemId": "i", "delta": "Hello"]]]
        XCTAssertEqual(timeline.consume(first), .applied)
        var gap = first; gap["sequence"] = 3; gap["event"]["params"]["delta"] = " world"
        XCTAssertEqual(timeline.consume(gap), .snapshotRequired)
        XCTAssertEqual(timeline.items.first?.text, "Hello")
        XCTAssertEqual(timeline.consume(first), .duplicate)
    }

    func testReasoningDisplaysOnlyExplicitSummary() {
        let row = TimelineItem(turnID: "t", raw: ["id": "r", "type": "reasoning", "content": [["text": "private"]], "summary": [["type": "summary_text", "text": "Checking the file"]]])
        XCTAssertEqual(row.text, "Checking the file")
        XCTAssertFalse(row.text.contains("private"))
    }

    func testSendRoutesQueueAndSteerWithStableUserIdentity() throws {
        let key = ThreadKey(computer: "c", store: "s", thread: "t")
        let chat = Chat(key: key, runtimeID: "r", raw: ["id": "t"])
        let queued = try Payloads.send(chat: chat, text: "next", input: [], activeTurn: "run", steer: false, settings: SendSettings(), clientID: "stable")
        XCTAssertEqual(queued.params["method"].string, "thread/queue/add")
        XCTAssertEqual(queued.params["params"]["clientUserMessageId"].string, "stable")
        let steer = try Payloads.send(chat: chat, text: "change", input: [], activeTurn: "run", steer: true, settings: SendSettings(), clientID: "stable")
        XCTAssertEqual(steer.params["params"]["expectedTurnId"].string, "run")
        XCTAssertThrowsError(try Payloads.send(chat: chat, text: "change", input: [], activeTurn: nil, steer: true, settings: SendSettings(), clientID: "stable"))
    }

    func testThreeViewedImagesKeepTheirCallAndPersistedHistoryOwner() throws {
        let chat = Chat(key: ThreadKey(computer: "pc", store: "s", thread: "child"), runtimeID: "desktop", raw: [:])
        let images: [JSON] = ["one", "two", "three"].map { id in
            ["type": "image", "status": "ready", "runtimeId": "history:s", "threadId": "child", "mediaId": .string(id)]
        }
        let item = TimelineItem(turnID: "turn", raw: ["id": "call", "type": "functionCallOutput", "pocketViewedImageGallery": true,
            "toolOutputBlocks": .array([["type": "text", "text": "Script completed"]] + images)])
        XCTAssertEqual(item.activityTitle, "已查看 3 张图像")
        let reads = try item.media.map { try chat.mediaOwner($0) }
        XCTAssertEqual(reads.map { $0["mediaId"].string }, ["one", "two", "three"])
        for read in reads {
            XCTAssertEqual(read["runtimeId"], "history:s")
            XCTAssertEqual(read["threadId"], "child")
            XCTAssertEqual(read["itemId"], "call")
            XCTAssertEqual(read["turnId"], "turn")
        }
        let block = item.media[0]
        XCTAssertThrowsError(try chat.mediaOwner(block.merging(["runtimeId": "history:other"])))
        XCTAssertThrowsError(try chat.mediaOwner(block.merging(["threadId": "parent"])))
        XCTAssertEqual(try chat.mediaOwner(block.merging(["runtimeId": "desktop"]))["runtimeId"], "desktop")
        XCTAssertEqual(try chat.mediaOwner(block.merging(["runtimeId": .null]))["runtimeId"], "desktop")
    }

    func testMediaRejectsWrongOffsetAndIdentity() throws {
        var accumulator = MediaAccumulator(id: "image", maxBytes: 100)
        try accumulator.append(["mediaId": "image", "offset": 0, "size": 6, "data": "YWJj", "eof": false])
        XCTAssertThrowsError(try accumulator.append(["mediaId": "other", "offset": 3, "size": 6, "data": "ZGVm", "eof": true]))
        XCTAssertThrowsError(try accumulator.append(["mediaId": "image", "offset": 1, "size": 6, "data": "ZGVm", "eof": true]))
        try accumulator.append(["mediaId": "image", "offset": 3, "size": 6, "data": "ZGVm", "eof": true])
        XCTAssertEqual(String(data: accumulator.data, encoding: .utf8), "abcdef")
        XCTAssertTrue(accumulator.complete)
    }
}
