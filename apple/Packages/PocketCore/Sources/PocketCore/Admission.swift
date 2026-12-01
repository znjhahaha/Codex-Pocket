import Foundation

public enum Admission {
    public static func assistantReceipt(_ value: JSON, commandID: String) -> DeliveryState {
        guard value["commandId"].string == commandID else { return .unknown }
        if value["accepted"] == true, value["status"].isNull || value["status"].string == "accepted", value["error"].isNull { return .accepted }
        if value["accepted"] == false, value["status"].string == "rejected" { return .rejected }
        return .unknown
    }
    public static func apns(capabilities: Set<String>, status: JSON, environment: String) -> Bool {
        capabilities.contains("push.apns.v1") && capabilities.contains("push/register") && status["configured"].bool && ["sandbox", "production"].contains(environment)
    }
    public static func sshTarget(_ target: JSON, pairing: JSON) throws -> JSON {
        // A reused host may listen on another port. Its authenticated bootstrap QR owns that port.
        let routes = pairing["routes"].array
        let lan = routes.first { $0["kind"].string == "lan" }
        guard let lan, let url = URLComponents(string: lan["url"].string), url.scheme == "tls",
              let port = url.port, (1...65535).contains(port) else { throw PocketError.protocolFailure("ssh_backend_port") }
        return target.merging(["backendPort": .integer(Int64(port))])
    }
    public static func resumeHandoff(_ operation: JSON, lastMessage: JSON?, now: Int64) -> Bool {
        let offer = operation["handoffRecovery"]
        guard offer["action"].string == "resume_original_handoff", operation["role"].string == "Coordinator",
              operation["phase"].string == "Paused", operation["suspended"] == false, operation["mapping"].isNull,
              offer["operationId"] == operation["id"], !operation["expected_generation"].string.isEmpty,
              offer["generation"] == operation["expected_generation"], !offer["messageIds"].array.isEmpty,
              offer["messageIds"] == operation["user_message_ids"], let message = lastMessage,
              message["role"].string == "User" else { return false }
        let id = message["id"].string.replacingOccurrences(of: "^user:", with: "", options: .regularExpression)
        let ids = offer["messageIds"].array.map { $0.string.replacingOccurrences(of: "^user:", with: "", options: .regularExpression) }
        let at = message["at_ms"].isNull ? message["atMs"].int : message["at_ms"].int
        return ids.contains(id) && at > 0 && now >= at && now - at <= 86_400_000
    }
}
