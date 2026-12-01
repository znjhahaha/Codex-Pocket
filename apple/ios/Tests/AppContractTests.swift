import XCTest
import PocketCore
@testable import CodexPocket

final class AppContractTests: XCTestCase {
    func testAPNsEnvironmentComesFromBuildConfiguration() {
        let value = Bundle.main.object(forInfoDictionaryKey: "PocketAPNsEnvironment") as? String
        XCTAssertTrue(["sandbox", "production"].contains(value ?? ""))
    }
    @MainActor func testComposerSelectionDoesNotGrantOwnership() {
        let model = PocketModel()
        model.selected = Chat(key: ThreadKey(computer: "host", store: "account", thread: "thread"), runtimeID: "runtime", raw: [:])
        XCTAssertFalse(model.canSend)
        XCTAssertFalse(model.canSendAssistant)
    }
    func testProductionBundleHasNoPhoneRuntime() {
        XCTAssertNil(Bundle.main.url(forResource: "codex", withExtension: nil))
        XCTAssertNil(Bundle.main.url(forResource: "codex-runtime", withExtension: "zip"))
    }
    func testSignedLinuxResourceHierarchyWhenStaged() {
        // Cloud archive stages these before XcodeGen. Missing packages are an actionable build failure.
        for architecture in ["aarch64", "x86_64"] {
            let directory = Bundle.main.url(forResource: architecture, withExtension: nil, subdirectory: "LinuxRuntimes")
            XCTAssertNotNil(directory, "Run scripts/apple/stage-linux-runtime.py before generating the project")
            if let directory {
                for file in ["runtime-manifest.json", "runtime-manifest.sig", "pocket-agent", "pocket-runtime-host"] { XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent(file).path), file) }
            }
        }
    }
}
