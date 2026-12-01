import Foundation

public struct PairingCode: Sendable {
    public let config: JSON
    public let token: String
    public let computerName: String
    public init(text: String, now: Int64 = Int64(Date().timeIntervalSince1970)) throws {
        guard text.utf8.count <= 65_536, let raw = try? JSON(text: text), raw["v"] == 1,
              raw["expiresAt"].int > now, !raw["pairingToken"].string.isEmpty,
              raw["pairingToken"].string.utf8.count <= 4096 else { throw PocketError.invalidPairing }
        let relay = raw["relayUrl"].string
        guard relay.isEmpty ? !raw["routes"].array.isEmpty : Self.validRelay(relay),
              raw["room"].string.range(of: "^[A-Za-z0-9_-]{1,256}$", options: .regularExpression) != nil,
              raw["certificateSha256"].string.range(of: "^[a-fA-F0-9]{64}$", options: .regularExpression) != nil,
              !raw["phoneToken"].string.isEmpty, raw["phoneToken"].string.utf8.count <= 4096,
              raw["phoneToken"].string.utf8.allSatisfy({ (33...126).contains($0) }) else { throw PocketError.invalidPairing }
        // Full route validation, including private network routes, belongs to the pinned transport.
        config = raw.merging(["pairingToken": .null, "expiresAt": .null, "v": .null,
                              "policy": raw["policy"].isNull ? "automatic" : raw["policy"]])
        token = raw["pairingToken"].string; computerName = raw["computerName"].string
    }
    private static func validRelay(_ text: String) -> Bool {
        guard let url = URLComponents(string: text) else { return false }
        return url.scheme == "wss" && !(url.host ?? "").isEmpty && url.user == nil && url.password == nil && url.fragment == nil
    }
}

public struct PairedComputer: Codable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var config: JSON
    public var deviceID: String
    public var deviceSecret: String
    public init(code: PairingCode, reply: JSON) throws {
        guard !reply["computerId"].string.isEmpty, !reply["deviceId"].string.isEmpty, !reply["deviceSecret"].string.isEmpty,
              code.config["computerId"].isNull || code.config["computerId"] == reply["computerId"] else { throw PocketError.invalidPairing }
        id = reply["computerId"].string; name = reply["computerName"].optionalString ?? code.computerName
        deviceID = reply["deviceId"].string; deviceSecret = reply["deviceSecret"].string
        config = code.config.merging(["computerId": .string(id)])
    }
    public var hello: JSON { ["protocol": 1, "deviceId": .string(deviceID), "deviceSecret": .string(deviceSecret)] }
    public func verifyHello(_ reply: JSON) throws {
        guard reply["protocol"] == 1, reply["computerId"].string == id else { throw PocketError.protocolFailure("identity_mismatch") }
    }
}
