import XCTest
@testable import PocketCore

final class RouteMigrationTests: XCTestCase {
    func testCancelledRouteSwitchStillDrainsTheOriginalReceipt() async throws {
        let old = TransportActivity()
        try old.begin()
        let closed = Task {
            await old.drain()
            return old.idle
        }
        closed.cancel()
        // Let the draining task close admission while the original request is still outstanding.
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            do { try old.begin() } catch { break }
            old.end()
            await Task.yield()
        }
        XCTAssertThrowsError(try old.begin())
        XCTAssertFalse(old.idle)
        old.end()
        let wasIdleAtClose = await closed.value
        XCTAssertTrue(wasIdleAtClose)
        await old.drain()
    }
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
