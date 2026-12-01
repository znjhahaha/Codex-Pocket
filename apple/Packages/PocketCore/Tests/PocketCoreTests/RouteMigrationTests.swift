import XCTest
@testable import PocketCore

final class RouteMigrationTests: XCTestCase {
    func testRetiringRouteKeepsBothOutstandingRequestsUntilTheyFinish() throws {
        let activity = TransportActivity()
        try activity.begin(); try activity.begin()
        activity.retire(); XCTAssertFalse(activity.idle)
        XCTAssertThrowsError(try activity.begin())
        activity.end(); XCTAssertFalse(activity.idle)
        activity.end(); XCTAssertTrue(activity.idle)
    }
    func testAutomaticDirectLeavesLANSSHAndUserPreferencesAlone() {
        let capabilities: Set<String> = ["p2p.v1"]
        for route in ["lan", "ssh", "p2p", ""] {
            XCTAssertFalse(DirectRoutePolicy.eligible(enabled: true, online: true, route: route, policy: "automatic", capabilities: capabilities))
        }
        XCTAssertTrue(DirectRoutePolicy.eligible(enabled: true, online: true, route: "relay", policy: "automatic", capabilities: capabilities))
        XCTAssertFalse(DirectRoutePolicy.eligible(enabled: false, online: true, route: "relay", policy: "automatic", capabilities: capabilities))
        XCTAssertFalse(DirectRoutePolicy.eligible(enabled: true, online: true, route: "relay", policy: "lan", capabilities: capabilities))
        XCTAssertFalse(DirectRoutePolicy.eligible(enabled: true, online: true, route: "relay", policy: "automatic", capabilities: []))
    }
}
