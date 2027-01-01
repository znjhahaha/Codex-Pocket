import XCTest
@testable import PocketCore

/// Port of Android `FeedbackSheetTest.kt`: a report says which versions it came from and nothing about the person's computer or conversations.
final class FeedbackReportTests: XCTestCase {
    private func runtime(online: Bool = true, version: String = "0.172.0", helper: String? = "1.0.10", bridge: String? = "1.0.10") -> Runtime {
        var raw: JSON = ["id": .string("desktop-1"), "source": .string("desktop"), "version": .string(version),
                         "configStoreId": .string("store-secret"), "online": .bool(online), "loadedThreadIds": [.string("thread-secret")]]
        if let helper { raw["helperVersion"] = .string(helper) }
        if let bridge { raw["bridgeVersion"] = .string(bridge) }
        return Runtime(raw)
    }

    private func report(paired: Bool = true, online: Bool = true, runtimes: [Runtime]? = nil) -> String {
        FeedbackReport.text(app: "1.0.10", code: "100", build: "development", system: "18.5", device: "iPhone17,1", locale: "zh-CN",
                            paired: paired, online: online, runtimes: runtimes ?? [runtime()])
    }

    func testTheReportNamesVersionsAndNothingThatIdentifiesTheComputer() {
        let text = report()
        XCTAssertTrue(text.hasPrefix("App: 1.0.10 (100), build development\niOS: 18.5, iPhone17,1\nLocale: zh-CN\nComputer: online\n"), text)
        XCTAssertTrue(text.hasSuffix("Runtime: desktop, Codex 0.172.0, Pocket 1.0.10, bridge 1.0.10, online"), text)
        for secret in ["KITCHEN-PC", "computer-secret", "store-secret", "thread-secret", "desktop-1"] {
            XCTAssertFalse(text.contains(secret), secret)
        }
    }

    func testAnUnpairedOrUnreachableComputerIsSaidPlainly() {
        XCTAssertTrue(report(paired: false, online: false, runtimes: []).contains("Computer: not paired"))
        XCTAssertTrue(report(online: false).contains("Computer: offline"))
        XCTAssertTrue(report(runtimes: [runtime(online: false, helper: nil, bridge: nil)]).contains("Pocket ?, bridge -, offline"))
        XCTAssertTrue(report(runtimes: [runtime(version: "")]).contains("Codex ?, "))
    }

    func testTheLinkOpensANewIssueWithTheReportInItsBody() {
        let url = FeedbackReport.url(report: report())
        XCTAssertTrue(url.hasPrefix("https://github.com/znjhahaha/Codex-Pocket/issues/new?body="), url)
        let encoded = String(url.dropFirst("https://github.com/znjhahaha/Codex-Pocket/issues/new?body=".count))
        let body = encoded.removingPercentEncoding ?? ""
        XCTAssertTrue(body.contains("Steps to reproduce"), body)
        XCTAssertTrue(body.contains(report()), body)
        XCTAssertFalse(url.contains(" ") || url.contains("\n"), url)
    }
}
