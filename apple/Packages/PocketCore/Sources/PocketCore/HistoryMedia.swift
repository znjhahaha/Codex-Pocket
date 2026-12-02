import Foundation

public enum HistoryMedia {
    /// An expired reference can be renewed once, in its original conversation and image slot.
    public static func read(_ block: JSON, in item: TimelineItem, chat: Chat, transport: any PocketTransport,
                            nativePaging: Bool) async throws -> Data {
        let owner = try chat.mediaOwner(block)
        guard let slot = item.media.firstIndex(of: block), item.media.lastIndex(of: block) == slot,
              ["ready", "recoverable", "expired"].contains(block["status"].string) else {
            throw PocketError.unavailable("这张图片暂不可读取。")
        }
        if block["status"].string != "expired", let bytes = try await readBytes(owner, transport: transport) { return bytes }
        let source: HistorySource = owner["runtimeId"].string.hasPrefix("history:") ? .persisted : .native
        let page = try await HistoryReader.read(transport: transport, chat: chat, source: source,
                                                knownTurns: [item.turnID], nativePaging: nativePaging)
        try Task.checkCancellation()
        let matches = page.turns.filter { $0["id"].string == item.turnID }.flatMap { $0["items"].array }
            .filter { $0["id"].string == item.itemID && $0["type"].string == item.kind }
        guard matches.count == 1 else { throw PocketError.unavailable("电脑上找不到这张图片。") }
        let fresh = TimelineItem(turnID: item.turnID, raw: matches[0]).media
        let replacement: JSON
        if !block["contentPart"].isNull {
            let samePart = fresh.filter { $0["contentPart"] == block["contentPart"] }
            guard samePart.count == 1 else { throw PocketError.unavailable("图片位置已变化。") }
            replacement = samePart[0]
        } else {
            guard fresh.count == item.media.count else { throw PocketError.unavailable("图片位置已变化。") }
            replacement = fresh[slot]
        }
        let renewed = try chat.mediaOwner(replacement)
        guard renewed["runtimeId"] == owner["runtimeId"], ["ready", "recoverable"].contains(replacement["status"].string),
              let bytes = try await readBytes(renewed, transport: transport) else { throw PocketError.unavailable("这张图片暂不可读取。") }
        return bytes
    }

    private static func readBytes(_ owner: JSON, transport: any PocketTransport) async throws -> Data? {
        var image = MediaAccumulator(id: owner["mediaId"].string)
        while !image.complete {
            try Task.checkCancellation()
            let params = owner.merging(["offset": .integer(Int64(image.data.count)), "maxBytes": 196608])
            let chunk = try await transport.request(method: "thread/media/read", params: params, commandID: nil, timeout: 15_000)
            guard chunk["mediaId"] == owner["mediaId"] else { throw PocketError.protocolFailure("media_identity") }
            if chunk["status"].string == "expired" { return nil }
            guard chunk["status"].string == "ready" else { throw PocketError.unavailable("这张图片暂不可读取。") }
            try image.append(chunk)
        }
        return image.data
    }
}
