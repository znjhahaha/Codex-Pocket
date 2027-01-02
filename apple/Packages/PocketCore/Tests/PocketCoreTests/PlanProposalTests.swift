import XCTest
@testable import PocketCore

final class PlanProposalTests: XCTestCase {
    private func planItem(_ text: String = "# Plan\n\nDo the requested work.", complete: Bool = true, turn: String = "p") -> TimelineItem {
        TimelineItem(turnID: turn, raw: ["id": "plan", "type": "plan", "text": .string(text)], complete: complete)
    }
    private func messageItem(_ text: String, turn: String = "implementation") -> TimelineItem {
        TimelineItem(turnID: turn, raw: ["id": "u", "type": "userMessage", "content": [["type": "text", "text": .string(text)]]])
    }
    private func timeline(_ items: [TimelineItem], active: String? = nil, turns: [String: String] = ["p": "completed"]) -> Timeline {
        var value = Timeline()
        value.items = items
        value.activeTurn = active
        for (id, status) in turns { value.turns[id] = TimelineTurn(["status": .string(status)], id: id) }
        return value
    }

    func testWritingRequiresCurrentLiveIncompletePlan() {
        let item = planItem("# Draft", complete: false, turn: "live")
        let live = timeline([item], active: "live", turns: ["live": "inProgress"])
        XCTAssertTrue(PlanPresentation.isWriting(item, live, online: true))
        XCTAssertFalse(PlanPresentation.isWriting(item, live, online: false))
        XCTAssertFalse(PlanPresentation.isWriting(planItem("# Draft", complete: true, turn: "live"), live, online: true))
        XCTAssertFalse(PlanPresentation.isWriting(item, timeline([item], active: "other", turns: ["live": "inProgress"]), online: true))
        var completed = live
        completed.completedTurns.insert("live")
        XCTAssertFalse(PlanPresentation.isWriting(item, completed, online: true))
        XCTAssertFalse(PlanPresentation.isWriting(item, timeline([item], active: "live", turns: ["live": "failed"]), online: true))
        XCTAssertFalse(PlanPresentation.isWriting(item, nil, online: true))
        let other = TimelineItem(turnID: "live", raw: ["id": "plan", "type": "reasoning", "text": "# Draft"], complete: false)
        XCTAssertFalse(PlanPresentation.isWriting(other, live, online: true))
    }

    func testOnlyLatestSuccessfulNativeProposalCanBeImplemented() {
        let proposal = planItem()
        XCTAssertNotNil(PlanPresentation.latest(timeline([proposal])))
        XCTAssertNil(PlanPresentation.latest(timeline([proposal], active: "next")))
        XCTAssertNil(PlanPresentation.latest(timeline([proposal], turns: ["p": "failed"])))
        XCTAssertNil(PlanPresentation.latest(timeline([proposal, messageItem("change it", turn: "next")], turns: ["p": "completed", "next": "completed"])))
        var renamed = proposal
        renamed.raw["type"] = "turn/plan/updated"
        XCTAssertNil(PlanPresentation.latest(timeline([renamed])))
        XCTAssertNil(PlanPresentation.latest(timeline([planItem("   ")])))
        // An execution step update is not a proposal, whatever words it carries.
        let update = TimelineItem(turnID: "p", raw: ["id": "update", "type": "plan", "text": "# Steps"])
        XCTAssertNotNil(PlanPresentation.latest(timeline([update])))
    }

    func testContentRevisionAndSyntheticMessageKeepNativeAssociation() {
        let plan = PlanPresentation.latest(timeline([planItem()]))!
        XCTAssertNotEqual(plan.revision, ProposedPlan(turnID: plan.turnID, itemID: plan.itemID, content: "changed").revision)
        XCTAssertEqual(plan.revision.count, 64)
        XCTAssertEqual(plan.prompt, "PLEASE IMPLEMENT THIS PLAN:\n# Plan\n\nDo the requested work.")
        XCTAssertEqual(plan.markdownFilename, "plan-" + String(plan.revision.prefix(12)) + ".md")
        let message = messageItem(plan.prompt)
        XCTAssertEqual(plan, PlanPresentation.implementedProposal(message, timeline([planItem(), message])))
        XCTAssertNil(PlanPresentation.implementedProposal(messageItem(plan.prompt + "\nextra"), timeline([planItem(), messageItem(plan.prompt + "\nextra")])))
        XCTAssertNil(PlanPresentation.implementedProposal(message, timeline([message])))
        XCTAssertNil(PlanPresentation.implementedProposal(messageItem("PLEASE IMPLEMENT THIS PLAN:\nother"), timeline([planItem(), messageItem("PLEASE IMPLEMENT THIS PLAN:\nother")])))
    }

    func testFeedbackDraftBelongsToItsChatRuntimeAndRevision() {
        let key = ThreadKey(computer: "c", store: "s", thread: "t")
        let plan = ProposedPlan(turnID: "p", itemID: "plan", content: "content")
        let draft = PlanFeedbackDraft(chatKey: key, runtimeID: "r", revision: plan.revision, text: "use a queue", previousPlanMode: false, previousModeKnown: true, previousModePending: false, modeRevision: 3)
        XCTAssertTrue(draft.matches(key, "r", plan))
        XCTAssertFalse(draft.matches(key, "other", plan))
        XCTAssertFalse(draft.matches(ThreadKey(computer: "c", store: "s", thread: "x"), "r", plan))
        XCTAssertFalse(draft.matches(key, "r", ProposedPlan(turnID: "p", itemID: "plan", content: "changed")))
        let decoded = try? JSONDecoder().decode(PlanFeedbackDraft.self, from: Data(try JSONEncoder().encode(draft)))
        XCTAssertEqual(decoded, draft)
    }
}
