import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum RouteDirectory {
    public static func updating(_ paired: PairedComputer, from snapshot: JSON) throws -> PairedComputer {
        guard snapshot["computerId"].isNull || snapshot["computerId"].string == paired.id else { throw PocketError.protocolFailure("route_identity") }
        guard snapshot.object.keys.contains("routes") else { return paired }
        guard case .array(let routes) = snapshot["routes"], routes.count <= 32 else { throw PocketError.protocolFailure("route_directory") }
        var identifiers: Set<String> = []
        for route in routes {
            let id = route["id"].string, kind = route["kind"].string
            guard id.range(of: "^[A-Za-z0-9_-]{1,128}$", options: .regularExpression) != nil, identifiers.insert(id).inserted,
                  ["lan", "relay", "cloudflare"].contains(kind), case .integer(let priority) = route["priority"], priority >= 0, priority <= Int64(UInt32.max),
                  let url = URLComponents(string: route["url"].string), route["url"].string.utf8.count <= 8192,
                  let host = url.host, !host.isEmpty, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { throw PocketError.protocolFailure("route_directory") }
            if !route["expiresAt"].isNull { guard case .integer(let expiry) = route["expiresAt"], expiry >= 0 else { throw PocketError.protocolFailure("route_expiry") } }
            if kind == "lan" {
                guard url.scheme == "tls", let port = url.port, (1...65535).contains(port), url.path.isEmpty, privateLiteral(host) else { throw PocketError.protocolFailure("route_lan") }
            } else {
                guard url.scheme == "wss", url.port == nil || (1...65535).contains(url.port!) else { throw PocketError.protocolFailure("route_public") }
            }
        }
        let policy = snapshot["routePolicy"].optionalString ?? snapshot["policy"].optionalString ?? paired.config["policy"].string
        guard ["automatic", "lan", "public"].contains(policy) else { throw PocketError.protocolFailure("route_policy") }
        var next = paired
        // A temporary empty directory does not remove the last usable route. Credentials and pin
        // are always inherited from the authenticated pairing, never from discovery metadata.
        if !routes.isEmpty { next.config["routes"] = .array(routes) }
        next.config["policy"] = .string(policy)
        return next
    }
    private static func privateLiteral(_ host: String) -> Bool {
        let host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host.contains(":") {
            #if canImport(Darwin) || canImport(Glibc)
            var bytes = [UInt8](repeating: 0, count: 16)
            let valid = bytes.withUnsafeMutableBytes { buffer in host.withCString { inet_pton(AF_INET6, $0, buffer.baseAddress) } }
            guard valid == 1 else { return false }
            return (bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] == 1) || (bytes[0] & 0xfe == 0xfc)
            #else
            return false
            #endif
        }
        let pieces = host.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 4, pieces.allSatisfy({ String($0).range(of: "^(0|[1-9][0-9]{0,2})$", options: .regularExpression) != nil }) else { return false }
        let bytes = pieces.compactMap { Int($0) }
        guard bytes.count == 4, bytes.allSatisfy({ (0...255).contains($0) }) else { return false }
        return bytes[0] == 10 || bytes[0] == 127 || (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
            (bytes[0] == 192 && bytes[1] == 168) || (bytes[0] == 169 && bytes[1] == 254 && (1...254).contains(bytes[2]))
    }
}

public struct PairedDevice: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var createdAt: Int64
    public init?(_ value: JSON) {
        guard !value["id"].string.isEmpty else { return nil }
        id = value["id"].string; name = value["name"].optionalString ?? "设备"; createdAt = value["createdAt"].int
    }
    public var revokeAction: WireAction { WireAction("devices/revoke", ["deviceId": .string(id)]) }
    public func verifyRevocation(_ reply: JSON) throws {
        guard reply["deviceId"].string == id, reply["revoked"] == true || reply["revoked"] == false else { throw PocketError.protocolFailure("device_revocation") }
    }
}
