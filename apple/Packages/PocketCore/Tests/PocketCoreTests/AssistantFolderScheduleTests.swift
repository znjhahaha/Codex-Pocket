import XCTest
@testable import PocketCore

final class AssistantFolderScheduleTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var context: AssistantContext {
        var state = AssistantState(); state.read(["scopeId": "profile", "runtimeId": "runtime", "conversationId": "conversation"])
        return AssistantContext(computer: "computer", state: state, generation: 7)
    }
    private func once(at: Int64) throws -> JSON {
        ["id": "one-shot", "missed_policy": "skip", "spec": ["prompt": "original", "writes": false, "directory": "/project",
         "kind": ["Once": ["at_ms": .integer(at)]], "zone": try AssistantSchedule.zone("UTC", now: Date(timeIntervalSince1970: Double(at) / 1000))]]
    }
    func testExpiredOneShotPromptAndMissedPolicyPreserveExactMillisecondsAndCoverage() throws {
        let ages: [Int64] = [3_600_000, 90 * 86_400_000]
        for age in ages {
            let at: Int64 = 1_800_000_000_000 - age + 123
            let original = try once(at: at)
            var draft = AssistantScheduleDraft(existing: original, now: now)
            draft.prompt = "changed prompt"; draft.missedPolicy = "run_once"
            let action = try draft.action(runtime: context.runtime, existing: original, context: context, now: now)
            XCTAssertEqual(action.params["spec"]["kind"], original["spec"]["kind"])
            XCTAssertEqual(action.params["spec"]["zone"], original["spec"]["zone"])
            XCTAssertEqual(action.params["spec"]["writes"], false)
            XCTAssertEqual(action.params["spec"]["prompt"], "changed prompt")
            XCTAssertEqual(action.params["missedPolicy"], "run_once")
        }
    }
    func testExplicitDateOrZoneChangeDoesNotGetExpiredRetentionException() throws {
        let original = try once(at: 1_799_999_000_123)
        var draft = AssistantScheduleDraft(existing: original, now: now)
        draft.date = draft.date.addingTimeInterval(-60)
        XCTAssertThrowsError(try draft.action(runtime: context.runtime, existing: original, context: context, now: now))
        draft = AssistantScheduleDraft(existing: original, now: now); draft.zone = "Asia/Shanghai"
        XCTAssertThrowsError(try draft.action(runtime: context.runtime, existing: original, context: context, now: now))
        draft.date = now.addingTimeInterval(3600)
        let moved = try draft.action(runtime: context.runtime, existing: original, context: context, now: now)
        XCTAssertEqual(moved.params["spec"]["kind"]["Once"]["at_ms"], 1_800_003_600_000)
        XCTAssertEqual(moved.params["spec"]["zone"]["name"], "Asia/Shanghai")
        draft.date = now.addingTimeInterval(-1)
        XCTAssertThrowsError(try draft.action(runtime: context.runtime, context: context, now: now))
    }
    func testRetainedOneShotStillValidatesPrompt() throws {
        let original = try once(at: 1_799_999_000_123)
        var draft = AssistantScheduleDraft(existing: original, now: now); draft.prompt = "bad\0text"
        XCTAssertThrowsError(try draft.action(runtime: context.runtime, existing: original, context: context, now: now))
        draft.prompt = " "
        XCTAssertThrowsError(try draft.action(runtime: context.runtime, existing: original, context: context, now: now))
    }
    func testFolderAcceptsExplicitRemotePathsWithoutHostPlatformRewriting() throws {
        for path in ["D:\\Pocket Conversations\\", "/Users/person/Pocket Notes", "/home/me/資料"] {
            let action = try AssistantFolder.action(path, context: context)
            XCTAssertEqual(action.method, "assistant/prepare")
            XCTAssertEqual(action.params, ["scopeId": "profile", "folder": .string(path)])
        }
        for path in ["", "~/Documents", "relative/path", "C:relative", "\\\\server\\share", "//server/share", "/safe/../other", "D:\\safe\\..\\other", "/bad\npath"] {
            XCTAssertThrowsError(try AssistantFolder.action(path, context: context), path)
        }
    }
    @MainActor func testFolderUsesOneWriteThenFreshExactReadbackAndAllowsRuntimeAdoption() async throws {
        var calls: [String] = []
        let requested = "D:\\Pocket Notes\\"
        let result = try await AssistantFolder.save(requested, context: context, write: { action in
            calls.append(action.method)
            XCTAssertEqual(action.params["folder"], .string(requested)); XCTAssertTrue(action.params["runtimeId"].isNull)
        }, read: {
            calls.append("assistant/read")
            return ["fresh": true, "scopeId": "profile", "runtimeId": "adopted", "defaultFolder": "d:/Pocket Notes"]
        })
        XCTAssertEqual(calls, ["assistant/prepare", "assistant/read"])
        XCTAssertEqual(result, "d:/Pocket Notes")
    }
    @MainActor func testFolderUnknownWriteIsNeverReplayedOrAssumedSaved() async {
        var writes = 0, reads = 0
        do {
            _ = try await AssistantFolder.save("/chosen", context: context, write: { _ in writes += 1; throw PocketError.uncertain("command") }, read: { reads += 1; return [:] })
            XCTFail("Unknown must stay unresolved")
        } catch { XCTAssertEqual(error as? PocketError, .uncertain("command")) }
        XCTAssertEqual(writes, 1); XCTAssertEqual(reads, 0)
    }
    @MainActor func testFolderMismatchedStaleOrForeignReadbackDoesNotRepeatWrite() async {
        let invalid: [JSON] = [["fresh": true, "scopeId": "profile", "defaultFolder": "/different"],
                               ["fresh": false, "scopeId": "profile", "defaultFolder": "/chosen"],
                               ["fresh": true, "scopeId": "other", "defaultFolder": "/chosen"],
                               ["fresh": true, "scopeId": "profile"]]
        for snapshot in invalid {
            var writes = 0
            do {
                _ = try await AssistantFolder.save("/chosen", context: context, write: { _ in writes += 1 }, read: { snapshot })
                XCTFail("Readback must match the exact selected directory and profile")
            } catch { XCTAssertEqual(writes, 1) }
        }
        XCTAssertThrowsError(try AssistantFolder.verified(["fresh": true, "scopeId": "profile", "defaultFolder": "/Chosen"], requested: "/chosen", context: context))
    }
}
