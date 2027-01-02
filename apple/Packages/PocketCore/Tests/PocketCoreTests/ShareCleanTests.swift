import XCTest
@testable import PocketCore

/// Port of Android `PocketProjectTest.kt`'s shareClean cases.
final class ShareCleanTests: XCTestCase {
    func testFractionsAndOrdinaryTextStay() {
        XCTAssertEqual(ShareClean.clean("81 字/秒。"), "81 字/秒。")
        XCTAssertEqual(ShareClean.clean("1/3"), "1/3")
    }

    func testLinksLoseTheirTargetAndLocalPathsAndTokensAreHidden() {
        let text = ShareClean.clean("[project](file:///private) D:\\secret\\file /home/me deviceId: token")
        XCTAssertTrue(text.contains("project"), text)
        for secret in ["private", "secret", "home", "token"] { XCTAssertFalse(text.contains(secret), text) }
    }

    func testIdentifiersAndDeviceLabelsAreReplaced() {
        XCTAssertEqual(ShareClean.clean("id 123e4567-e89b-12d3-a456-426614174000 done"), "id ••• done")
        XCTAssertEqual(ShareClean.clean("设备标识：abc123"), "•••")
        XCTAssertEqual(ShareClean.clean("computerId=xyz"), "•••")
        XCTAssertEqual(ShareClean.clean("home folder ~/notes/a.txt"), "home folder •••")
    }
}
