import Foundation

public struct PushRegistration: Codable, Equatable, Sendable {
    public var token: String
    public var environment: String
    public var confirmedAt: Date
    public init(token: String, environment: String, confirmedAt: Date) { self.token = token; self.environment = environment; self.confirmedAt = confirmedAt }
    /// The gateway expires at 30 days. Refresh after 20 days on the next foreground connection.
    public func needsRefresh(token: String, environment: String, now: Date) -> Bool {
        self.token != token || self.environment != environment || now < confirmedAt || now.timeIntervalSince(confirmedAt) >= 20 * 86400
    }
}

public struct PendingPushRoute: Codable, Equatable, Sendable {
    public var eventID: String
    public var computerID: String?
    public var deviceID: String?
    public init?(eventID: String, computerID: String? = nil, deviceID: String? = nil) {
        guard UUID(uuidString: eventID) != nil else { return nil }
        self.eventID = eventID; self.computerID = computerID; self.deviceID = deviceID
    }
    public func origin(in computers: [PairedComputer], current: PairedComputer?) throws -> PairedComputer? {
        if let deviceID {
            let matches = computers.filter { $0.deviceID == deviceID }
            guard matches.count == 1, let target = matches.first else { throw PocketError.unavailable("请先配对这条通知所属的电脑。") }
            guard computerID == nil || target.id == computerID else { throw PocketError.protocolFailure("push_origin") }
            return target
        }
        if let computerID {
            guard let target = computers.first(where: { $0.id == computerID }) else { throw PocketError.unavailable("请先配对这条通知所属的电脑。") }
            return target
        }
        return current
    }
}

/// A notification can arrive before App initialization. Ownership moves only after it is delivered.
public struct NotificationInbox: Sendable {
    public private(set) var route: PendingPushRoute?
    public private(set) var token: String?
    public private(set) var noteID: Int?
    public init() {}
    public mutating func receive(_ route: PendingPushRoute) { self.route = route }
    public mutating func receiveToken(_ token: String) { self.token = token }
    public mutating func receiveNote(_ id: Int) { noteID = id }
    public mutating func take(ready: Bool) -> (PendingPushRoute?, String?, Int?)? {
        guard ready else { return nil }
        let value = (route, token, noteID); route = nil; token = nil; noteID = nil; return value
    }
}
