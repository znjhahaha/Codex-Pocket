#if DEBUG
import Foundation
import UIKit
import PocketCore

/// A message from the live runtime and a child's tool result served by persisted history.
struct GalleryFixture: PocketTransport {
    let images: [Data]

    @MainActor init() {
        let inks = [UIColor(red: 0.85, green: 0.26, blue: 0.17, alpha: 1),
                    UIColor(red: 0.15, green: 0.64, blue: 0.36, alpha: 1),
                    UIColor(red: 0.17, green: 0.37, blue: 0.80, alpha: 1)]
        let size = CGSize(width: 400, height: 144)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        images = inks.enumerated().map { index, ink in
            UIGraphicsImageRenderer(size: size, format: format).pngData { canvas in
                let brush = canvas.cgContext
                brush.setFillColor(ink.cgColor)
                brush.fill(CGRect(origin: .zero, size: size))
                brush.setFillColor(UIColor.white.withAlphaComponent(0.82).cgColor)
                let x = CGFloat(50 + index * 120)
                brush.fillEllipse(in: CGRect(x: x, y: 16, width: 32, height: 32))
                brush.setFillColor(UIColor.black.withAlphaComponent(0.25).cgColor)
                brush.move(to: CGPoint(x: 0, y: 121))
                brush.addLine(to: CGPoint(x: x + 50, y: 86))
                brush.addLine(to: CGPoint(x: 400, y: 126))
                brush.addLine(to: CGPoint(x: 400, y: 144))
                brush.addLine(to: CGPoint(x: 0, y: 144))
                brush.fillPath()
            }
        }
    }

    static func turn(child: Bool, message: Bool = false, renewed: Bool = false) -> JSON {
        let ids = child ? ["sea", renewed ? "sun" : "expired-sun", "grove"] : ["sun", "grove", "sea"]
        let blocks: [JSON] = ids.enumerated().map { slot, id in
            var block: JSON = ["type": .string(message ? "localImage" : "image"), "status": "ready",
                               "mediaId": .string(id), "runtimeId": .string(child ? "history:account" : "runtime"),
                               "threadId": .string(child ? "child-task" : "thread"), "mimeType": "image/png"]
            if message { block["contentPart"] = .integer(Int64(slot + 1)) }
            return block
        }
        let item: JSON = !message
            ? ["type": "functionCallOutput", "id": "tool", "pocketViewedImageGallery": true,
               "toolOutputBlocks": .array([["type": "text", "text": "合成图像"]] + blocks)]
            : ["type": "userMessage", "id": "message", "content": .array([["type": "text", "text": "三幅风景习作"]] + blocks)]
        var items = [item]
        if message {
            // A neighbouring call must never become another page of the message.
            items.insert(["type": "functionCallOutput", "id": "tool", "pocketViewedImageGallery": true,
                          "toolOutputBlocks": [["type": "image", "mediaId": "sea", "status": "ready",
                                                "runtimeId": "runtime", "threadId": "thread"]]], at: 0)
        }
        if !child {
            items.append(["type": "collabAgentToolCall", "id": "collaboration", "receiverThreadIds": ["child-task"],
                          "agentsStates": ["child-task": ["nickname": "Ada", "status": "completed"]]])
        }
        return ["id": .string(child ? "child-turn" : "parent-turn"), "status": "completed", "items": .array(items)]
    }

    func request(method: String, params: JSON, commandID: String?, timeout: UInt32) async throws -> JSON {
        let child = params["threadId"] == "child-task"
        guard commandID == nil, child || params["threadId"] == "thread" else { throw PocketError.staleConnection }
        if method == "threads/history/read", child, params["computerId"] == "fixture", params["configStoreId"] == "account" {
            return ["thread": ["id": "child-task"], "data": .array([Self.turn(child: true, renewed: true)])]
        }
        let id = params["mediaId"].string
        guard method == "thread/media/read", params["runtimeId"].string == (child ? "history:account" : "runtime"),
              params["turnId"].string == (child ? "child-turn" : "parent-turn"), (child ? ["tool"] : ["tool", "message"]).contains(params["itemId"].string)
        else { throw PocketError.protocolFailure("fixture_media_owner") }
        if child, id == "expired-sun" { return ["mediaId": .string(id), "status": "expired"] }
        guard let index = ["sun", "grove", "sea"].firstIndex(of: id) else { throw PocketError.protocolFailure("fixture_media_id") }
        let data = images[index]
        let offset = Int(params["offset"].int)
        guard data.indices.contains(offset), params["maxBytes"].int > 0 else { throw PocketError.protocolFailure("fixture_offset") }
        let end = offset + min(data.count - offset, Int(params["maxBytes"].int), 512)
        return ["mediaId": .string(id), "status": "ready", "offset": params["offset"], "size": .integer(Int64(data.count)),
                "eof": .bool(end == data.count), "data": .string(data.subdata(in: offset..<end).base64EncodedString())]
    }

    func connect(config: JSON) async throws { throw PocketError.protocolFailure("fixture_offline") }
    func nextEvent() async throws -> JSON? { nil }
    func disconnect() async {}
}
#endif
