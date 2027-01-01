import XCTest
@testable import PocketCore

final class AssistantActionsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var state: AssistantState {
        var state = AssistantState(); state.read(["runtimeId": "runtime", "scopeId": "scope", "conversationId": "current", "fresh": true]); return state
    }
    private var context: AssistantContext { AssistantContext(computer: "computer", state: state, generation: 4) }
    private var project: Chat { Chat(key: ThreadKey(computer: "computer", store: "store", thread: "thread"), runtimeID: "source", raw: [:]) }
    private var proof: JSON { ["sourceRuntimeId": "source", "sourceConfigStoreId": "store", "threadId": "thread", "verified": true, "writable": true, "sourceGeneration": "g", "permissionRevision": "p"] }
    private var schedule: JSON { ["id": "schedule", "missed_policy": "skip", "spec": ["prompt": "old", "writes": true, "directory": "/project", "zone": ["name": "UTC"], "kind": ["Interval": ["every_ms": 3_600_000, "anchor_ms": 1_700_000_000_000]]]] }
    func testScheduleEditPreservesOriginalAuthorityAndCadence() throws {
        var draft = AssistantScheduleDraft(existing: schedule, now: now)
        draft.prompt = "edited"; draft.writes = false; draft.missedPolicy = "run_once"
        let action = try draft.action(runtime: "runtime", existing: schedule, project: project, context: context, now: now)
        XCTAssertEqual(action.method, "assistant/schedule/update")
        XCTAssertEqual(Set(action.params.object.keys), ["runtimeId", "scheduleId", "spec", "missedPolicy"])
        XCTAssertEqual(action.params["spec"]["writes"], true)
        XCTAssertEqual(action.params["spec"]["kind"], schedule["spec"]["kind"])
        XCTAssertEqual(action.params["missedPolicy"], "run_once")
        XCTAssertTrue(action.params["spec"]["directory"].isNull)
        var readonly = schedule; readonly["spec"]["writes"] = false; draft.writes = true
        let safe = try draft.action(runtime: "runtime", existing: readonly, context: context, now: now)
        XCTAssertEqual(safe.params["spec"]["writes"], false)
    }
    func testExternalScheduleWriteRequiresExactCurrentReadProof() throws {
        var draft = AssistantScheduleDraft(now: now, zone: "UTC"); draft.prompt = "change project"; draft.writes = true
        XCTAssertThrowsError(try draft.action(runtime: "runtime", project: project, context: context, now: now))
        let verified = try AssistantProjectProof(chat: project, context: context, reply: proof)
        let action = try draft.action(runtime: "runtime", project: project, proof: verified, context: context, now: now)
        XCTAssertEqual(action.params["sourceConfigStoreId"], "store"); XCTAssertEqual(action.params["sourceRuntimeId"], "source")
        XCTAssertEqual(action.params["threadId"], "thread"); XCTAssertEqual(action.params["spec"]["writes"], true)
        let changed = AssistantContext(computer: "computer", state: state, generation: 5)
        XCTAssertThrowsError(try draft.action(runtime: "runtime", project: project, proof: verified, context: changed, now: now))
        var wrong = proof; wrong["threadId"] = "other"
        XCTAssertThrowsError(try AssistantProjectProof(chat: project, context: context, reply: wrong))
        let invalidProofValues: [JSON] = [" ", "bad\0revision", .string(String(repeating: "x", count: 257)), 42]
        for value in invalidProofValues {
            wrong = proof; wrong["permissionRevision"] = value
            XCTAssertThrowsError(try AssistantProjectProof(chat: project, context: context, reply: wrong))
        }
        XCTAssertThrowsError(try draft.action(runtime: "other-runtime", project: project, proof: verified, context: context, now: now))
    }
    func testGeneralScheduleDoesNotInventExternalProjectAuthorization() throws {
        var draft = AssistantScheduleDraft(now: now, zone: "UTC"); draft.prompt = "write a report"; draft.writes = true
        let action = try draft.action(runtime: "runtime", context: context, now: now)
        XCTAssertTrue(action.params["threadId"].isNull); XCTAssertEqual(action.params["spec"]["writes"], false)
        XCTAssertTrue(action.params["spec"]["directory"].isNull)
    }
    func testPromptEditRetainsSubminuteCadenceFromAnotherClient() throws {
        var existing = schedule; existing["spec"]["kind"]["Interval"]["every_ms"] = 15_000
        var draft = AssistantScheduleDraft(existing: existing, now: now); draft.prompt = "only change the prompt"
        let unchanged = try draft.action(runtime: "runtime", existing: existing, context: context, now: now)
        XCTAssertEqual(unchanged.params["spec"]["kind"], existing["spec"]["kind"])
        draft.interval = 2
        let changed = try draft.action(runtime: "runtime", existing: existing, context: context, now: now)
        XCTAssertEqual(changed.params["spec"]["kind"]["Interval"]["every_ms"], 120_000)
        XCTAssertEqual(changed.params["spec"]["kind"]["Interval"]["anchor_ms"], .integer(Int64(now.timeIntervalSince1970 * 1000)))
    }
    func testWeeklyEditRetainsWeekdayAndMissedPolicy() throws {
        var existing = schedule
        existing["spec"]["kind"] = ["Weekly": ["weekday": 4, "hour": 9, "minute": 30]]
        existing["missed_policy"] = "run_once"
        let draft = AssistantScheduleDraft(existing: existing, now: now)
        let action = try draft.action(runtime: "runtime", existing: existing, context: context, now: now)
        XCTAssertEqual(action.params["spec"]["kind"], existing["spec"]["kind"])
        XCTAssertEqual(action.params["missedPolicy"], "run_once")
    }
    private var models: [JSON] { [["id": "a", "model": "work", "isDefault": true, "supportedReasoningEfforts": [["reasoningEffort": "low"], ["reasoningEffort": "high"]]], ["id": "b", "model": "chief", "supported_reasoning_efforts": ["low"]]] }
    func testEffortChoicesFollowEffectiveRoleAndPublishedCatalog() throws {
        let settings: JSON = ["model": "work", "coordinator_model": "chief", "effort": "low"]
        XCTAssertEqual(AssistantModels.efforts(AssistantModels.effective(settings: settings, models: models, coordinator: true)!), ["low"])
        XCTAssertThrowsError(try AssistantModels.patch(settings: settings, models: models, coordinator: true, effort: "high", selectingEffort: true))
        XCTAssertEqual(try AssistantModels.patch(settings: settings, models: models, coordinator: true, effort: "low", selectingEffort: true), ["coordinator_effort": "low"])
        XCTAssertThrowsError(try AssistantModels.patch(settings: settings, models: models, coordinator: false, effort: "high", selectingEffort: true), "Task effort would be inherited by an incompatible coordinator")
    }
    func testModelChangeClearsOnlyItsUnsupportedExplicitEffort() throws {
        let settings: JSON = ["model": "work", "effort": "high", "coordinator_effort": "low"]
        let patch = try AssistantModels.patch(settings: settings, models: models, coordinator: false, model: "chief", selectingEffort: false)
        XCTAssertEqual(patch, ["model": "chief", "effort": .null])
        XCTAssertTrue(patch["coordinator_effort"].isNull); XCTAssertFalse(patch.object.keys.contains("coordinator_effort"))
        XCTAssertThrowsError(try AssistantModels.patch(settings: settings, models: models, coordinator: true, model: "unadvertised", selectingEffort: false))
    }
    func testCatalogAcceptsOnlyBrokerModelAndEffortMetadata() {
        let raw: JSON = [["slug": "named", "supportedReasoningEfforts": "invalid", "reasoning_efforts": ["high", ["effort": "high"], "provider-max", " high", "bad\n", .string(String(repeating: "x", count: 65))]], ["model": "hidden", "hidden": true], ["id": "id-only"], ["model": "named"]]
        let catalog = AssistantModels.catalog(raw)
        XCTAssertEqual(catalog.count, 1)
        XCTAssertEqual(AssistantModels.name(catalog[0]), "named")
        XCTAssertEqual(AssistantModels.efforts(catalog[0]), ["high", "provider-max"])
    }
    func testTaskFollowupUsesOriginConversationAndNoWorkspaceAcquisition() throws {
        let task: JSON = ["id": "task", "conversationId": "original", "status": "done", "reconciliation_required": false]
        let action = try AssistantTaskActions.followup(task: task, context: context, fallbackConversation: "current", text: "continue")
        XCTAssertEqual(action.method, "assistant/send"); XCTAssertEqual(action.params["conversationId"], "original")
        XCTAssertEqual(action.params["taskId"], "task"); XCTAssertEqual(action.params["scopeId"], "scope")
        XCTAssertTrue(action.params["threadId"].isNull); XCTAssertTrue(action.params["sourceRuntimeId"].isNull)
        var uncertain = task; uncertain["reconciliation_required"] = true
        XCTAssertThrowsError(try AssistantTaskActions.followup(task: uncertain, context: context, fallbackConversation: "current", text: "again"))
        uncertain["reconciliation_required"] = .null
        XCTAssertThrowsError(try AssistantTaskActions.followup(task: uncertain, context: context, fallbackConversation: "current", text: "again"))
    }
    func testTaskMemoryInheritsDisabledAncestorWithoutChangingIt() {
        let snapshot: JSON = ["memoryDisabledTasks": ["parent"], "tasks": [["id": "child", "assignment": ["continue_from_task": "parent"]], ["id": "parent"]]]
        XCTAssertEqual(AssistantTaskActions.memoryBlocker(taskID: "child", snapshot: snapshot), "parent")
        XCTAssertFalse(AssistantTaskActions.memoryEnabled(taskID: "child", snapshot: snapshot))
        XCTAssertTrue(AssistantTaskActions.memoryEnabled(taskID: "unrelated", snapshot: snapshot))
    }
    func testMemoryUsageJoinsExecutionOperationsAndExcludesOtherTasks() {
        let snapshot: JSON = ["operations": [["id": "run-1", "task_id": "task"], ["id": "run-2", "task_id": "task"], ["id": "other-run", "task_id": "other"]],
                              "memoryUsage": ["run-1": ["shared", "first"], "run-2": ["shared", "second"], "other-run": ["private"], "task": ["wrong-key"]]]
        XCTAssertEqual(AssistantTaskActions.usedMemories(taskID: "task", snapshot: snapshot), ["shared", "first", "second"])
    }
    func testTaskDraftTransferSurvivesRestartAndPreservesNewTyping() {
        var entry = OutboxEntry(computer: "computer", scope: "task-scope", action: WireAction("assistant/send"), draft: "sent", draftRevision: 7)
        let stale = DraftSnapshot(text: "sent", revision: 7)
        for state in [DeliveryState.waiting, .submitted, .unknown, .accepted, .rejected] {
            entry.state = state
            XCTAssertEqual(AssistantTaskActions.draftAfterTransfer(stale, scope: "task-scope", receiptFloor: 0, entries: [entry]), DraftSnapshot(revision: 8))
        }
        let newer = DraftSnapshot(text: "sent again deliberately", revision: 9)
        XCTAssertEqual(AssistantTaskActions.draftAfterTransfer(newer, scope: "task-scope", receiptFloor: 8, entries: [entry]), newer)
        XCTAssertEqual(AssistantTaskActions.draftAfterTransfer(stale, scope: "different-task", receiptFloor: 0, entries: [entry]), stale)
        XCTAssertEqual(AssistantTaskActions.draftAfterTransfer(stale, scope: "task-scope", receiptFloor: 8, entries: []), DraftSnapshot(revision: 8))
    }
    func testPreparationRequiresFreshIdleEvidenceAndDoesNotCarryRuntimeOrFolder() {
        var candidate = state; candidate.raw["enabled"] = false; candidate.raw["preparationStatus"] = "idle"
        XCTAssertTrue(candidate.needsAutomaticPreparation)
        XCTAssertEqual(context.preparation.params, ["scopeId": "scope"])
        let patches: [[String: JSON]] = [["fresh": false], ["paused": true], ["dispatchInFlight": true], ["preparationStatus": "preparing"], ["error": "assistant_needs_login"]]
        for patch in patches {
            var blocked = candidate; blocked.raw = blocked.raw.merging(patch); XCTAssertFalse(blocked.needsAutomaticPreparation)
        }
        XCTAssertNil(candidate.arrivalLine(elapsed: 5.9)); XCTAssertEqual(candidate.arrivalLine(elapsed: 6), "稍等一下")
    }
    func testCapturedContextRejectsConnectionComputerAndConversationChanges() {
        XCTAssertTrue(context.matches(computer: "computer", state: state, generation: 4))
        XCTAssertFalse(context.matches(computer: "other", state: state, generation: 4))
        XCTAssertFalse(context.matches(computer: "computer", state: state, generation: 5))
        var switched = state; switched.selectedConversation = "other"
        XCTAssertFalse(context.matches(computer: "computer", state: switched, generation: 4))
    }
    func testPersistentEffortIsOfferedOnlyForGpt63AndNeverForOthers() throws {
        // Port of Android PersistentEffortTest: only advertised GPT-6.3 slugs may offer or keep persistent.
        func catalog(_ slug: String) -> JSON {
            ["id": "alias", "model": .string(slug), "displayName": "GPT-6.3 Astra",
             "supportedReasoningEfforts": [["reasoningEffort": "persistent"], ["reasoningEffort": "low"], ["reasoningEffort": "max"]]]
        }
        for slug in ["gpt-6.3", "gpt-6.3-astra", "provider/gpt-6.3-astra"] {
            XCTAssertTrue(isGpt63(slug), slug)
            let model = catalog(slug)
            XCTAssertEqual(AssistantModels.effortChoices(model), ["low", "max", persistentEffort], slug)
            XCTAssertTrue(AssistantModels.supportsEffort(model, persistentEffort), slug)
            XCTAssertTrue(NativeModel(model).supportsEffort(persistentEffort), slug)
            let without: JSON = ["id": "alias", "model": .string(slug), "supportedReasoningEfforts": [["reasoningEffort": "max"]]]
            XCTAssertEqual(AssistantModels.effortChoices(without), ["max"], slug)
            XCTAssertFalse(AssistantModels.supportsEffort(without, persistentEffort), slug)
        }
        for slug in ["gpt-6.2-astra", "gpt-6.30", "gpt-6.3-astra/other", "custom", "gpt-6.4"] {
            XCTAssertFalse(isGpt63(slug), slug)
            let model = catalog(slug)
            XCTAssertEqual(AssistantModels.effortChoices(model), ["low", "max"], slug)
            XCTAssertFalse(AssistantModels.supportsEffort(model, persistentEffort), slug)
            XCTAssertFalse(NativeModel(model).supportsEffort(persistentEffort), slug)
            XCTAssertTrue(AssistantModels.supportsEffort(model, "max"), slug)
        }
        let gpt = catalog("gpt-6.3"), other = catalog("other")
        let settings: JSON = ["model": "other", "coordinator_model": "gpt-6.3"]
        let models: [JSON] = [gpt, other]
        XCTAssertEqual(try AssistantModels.patch(settings: settings, models: models, coordinator: true, effort: persistentEffort, selectingEffort: true), ["coordinator_effort": .string(persistentEffort)])
        XCTAssertThrowsError(try AssistantModels.patch(settings: settings, models: models, coordinator: false, effort: persistentEffort, selectingEffort: true))
    }
}
