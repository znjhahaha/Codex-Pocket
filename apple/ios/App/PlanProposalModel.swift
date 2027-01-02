import Foundation
import PocketCore

/// A proposed plan: the dock that offers to implement it, the feedback written about it, and the skip that keeps the
/// dock away until the card is tapped. Only an exact, unchanged native proposal can be acted on.
extension PocketModel {
    /// Why the proposed plan cannot be acted on just now, or nil when it can.
    func planUnavailable(_ plan: ProposedPlan) -> String? {
        guard let chat = selected else { return "此方案仅供阅读" }
        if chat.subagent { return "此方案仅供阅读" }
        if chat.archived { return "已归档会话仅供阅读" }
        if PlanPresentation.latest(timeline)?.revision != plan.revision || resolvedPlans.contains(plan.revision) { return "此方案已处理或已更新" }
        if !online || selectedRuntime?.online != true { return "连接电脑后可实施计划" }
        if historyLoading || historyError != nil { return "正在核对最新计划" }
        if chat.conflict { return "请先确认会话归属" }
        if unresolved { return "请先核对上一次提交结果" }
        if busy.contains("send") || busy.contains("plan-send") { return "正在提交" }
        if approvals.contains(where: { $0.threadID == chat.key.thread && $0.runtimeID == chat.runtimeID }) { return "请先处理待审批请求" }
        if !supports("turn/start") { return "当前运行时不支持实施计划" }
        if settings.model == nil || settings.model?.isEmpty == true { return "模型同步后可实施计划" }
        return nil
    }

    /// The feedback the open conversation is writing about `plan`, when the editor belongs to it.
    func planFeedbackFor(_ plan: ProposedPlan) -> PlanFeedbackDraft? {
        guard let chat = selected else { return nil }
        return planFeedback.flatMap { $0.matches(chat.key, chat.runtimeID, plan) ? $0 : nil }
    }

    private func persistPlans(_ scope: String) async {
        guard let store else { return }
        try? await store.put(Array(resolvedPlans), bucket: "planResolved", key: scope)
        try? await store.put(planAttempts, bucket: "planAttempts", key: scope)
    }

    /// The reader skipped the proposal: the dock goes away; the card keeps a way to bring it back.
    func dismissPlan(_ plan: ProposedPlan) async {
        guard let chat = selected, !chat.subagent, PlanPresentation.latest(timeline)?.revision == plan.revision else { return }
        await cancelPlanFeedback(plan)
        dismissedPlans.insert(plan.revision)
        if let store { try? await store.put(Array(dismissedPlans), bucket: "planDismissed", key: chat.id) }
    }

    @discardableResult
    func reopenPlan(_ plan: ProposedPlan) async -> Bool {
        guard let chat = selected, planUnavailable(plan) == nil else { return false }
        dismissedPlans.remove(plan.revision)
        if let store { try? await store.put(Array(dismissedPlans), bucket: "planDismissed", key: chat.id) }
        return true
    }

    /// A dedicated editor never consumes the ordinary draft, references or attachments. The conversation is put in
    /// plan mode while the feedback is written, and the mode before that is kept so leaving puts it back.
    @discardableResult
    func beginPlanFeedback(_ plan: ProposedPlan) async -> Bool {
        guard let chat = selected, planUnavailable(plan) == nil else { return false }
        if let feedback = planFeedback, feedback.matches(chat.key, chat.runtimeID, plan) { return true }
        planModeRevision &+= 1
        let draft = PlanFeedbackDraft(chatKey: chat.key, runtimeID: chat.runtimeID, revision: plan.revision,
                                      previousPlanMode: settings.plan, previousModeKnown: settings.modeKnown,
                                      previousModePending: pendingSettings, modeRevision: planModeRevision)
        settings.plan = true; settings.modeKnown = true; pendingSettings = true
        planFeedback = draft
        if let store {
            try? await store.put(draft, bucket: "planFeedback", key: chat.id)
            try? await store.put(settings, bucket: "settings", key: chat.id)
        }
        return true
    }

    func editPlanFeedback(_ plan: ProposedPlan, text: String) async {
        guard let chat = selected, var draft = planFeedback, draft.matches(chat.key, chat.runtimeID, plan) else { return }
        if busy.contains("send") || busy.contains("plan-send") || resolvedPlans.contains(plan.revision) || PlanPresentation.latest(timeline)?.revision != plan.revision { return }
        guard draft.text != text else { return }
        draft.text = text
        planFeedback = draft
        if let store { try? await store.put(draft, bucket: "planFeedback", key: chat.id) }
    }

    func cancelPlanFeedback(_ plan: ProposedPlan) async {
        guard let chat = selected, let draft = planFeedback, draft.matches(chat.key, chat.runtimeID, plan) else { return }
        if busy.contains("send") || busy.contains("plan-send") || resolvedPlans.contains(plan.revision) { return }
        if planModeRevision == draft.modeRevision {
            planModeRevision &+= 1
            settings.plan = draft.previousPlanMode
            settings.modeKnown = draft.previousModeKnown
            pendingSettings = draft.previousModePending
            if let store { try? await store.put(settings, bucket: "settings", key: chat.id) }
        }
        planFeedback = nil
        if let store { try? await store.remove(bucket: "planFeedback", key: chat.id) }
    }

    func implementPlan(_ plan: ProposedPlan) async throws { try await submitPlan(plan, feedback: nil) }

    func submitPlanFeedback(_ plan: ProposedPlan) async throws {
        guard let chat = selected, let draft = planFeedback, draft.matches(chat.key, chat.runtimeID, plan),
              !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        try await submitPlan(plan, feedback: draft.text)
    }

    private func submitPlan(_ plan: ProposedPlan, feedback: String?) async throws {
        guard let selected else { return }
        if let reason = planUnavailable(plan) { throw PocketError.unavailable(reason) }
        let ticket = selection, link = generation
        let chat = try await requireAccess(selected)
        guard selection == ticket, generation == link, self.selected?.id == chat.id else { throw PocketError.staleConnection }
        if let reason = planUnavailable(plan) { throw PocketError.unavailable(reason) }
        guard PlanPresentation.latest(timeline)?.revision == plan.revision else { throw PocketError.unavailable("此方案已处理或已更新") }
        if let feedback {
            guard let draft = planFeedback, draft.matches(chat.key, chat.runtimeID, plan), draft.text == feedback else {
                throw PocketError.unavailable("方案已更新，请重新填写修改意见。")
            }
        }
        guard !chat.subagent, !chat.conflict else { throw PocketError.unavailable("此方案仅供阅读") }
        var sendSettings = settings
        sendSettings.plan = feedback != nil
        sendSettings.modeKnown = true
        if sendSettings.plan && sendSettings.model == nil { throw PocketError.unavailable("请先选择 Plan 使用的模型。") }
        let text = feedback ?? plan.prompt
        let action = try Payloads.send(chat: chat, text: StashText.wire(text, notes: notes), input: [], activeTurn: timeline.activeTurn,
                                       steer: false, settings: sendSettings, clientID: UUID().uuidString)
        guard supports(action.params["method"].string) else { throw PocketError.unavailable("电脑端暂不支持这次发送方式。") }
        let commandID = UUID().uuidString
        // Claimed before dispatch: a second tap can never submit the same proposal twice.
        if resolvedPlans.contains(plan.revision) { throw PocketError.unavailable("此方案已经提交，请先核对结果") }
        resolvedPlans.insert(plan.revision)
        planAttempts[plan.revision] = ["command": .string(commandID), "feedback": .bool(feedback != nil), "text": .string(text)]
        await persistPlans(chat.id)
        do {
            let reply = try await mutate(action, scope: chat.id, id: commandID)
            if self.selected?.id == chat.id {
                let turn = reply["turn"]["id"].optionalString ?? reply["turnId"].optionalString
                if let turn, !timeline.completedTurns.contains(turn), timeline.activeTurn == nil { timeline.activeTurn = turn }
            }
            await settlePlan(scope: chat.id, key: chat.key, revision: plan.revision, commandID: commandID, accepted: true)
            await saveDrafts(); try await loadHistory(); try await loadQueue()
        } catch let refusal as DefiniteRejection {
            await settlePlan(scope: chat.id, key: chat.key, revision: plan.revision, commandID: commandID, accepted: false)
            throw refusal
        } catch let failure as PocketError {
            if case .uncertain = failure { throw failure }
            await settlePlan(scope: chat.id, key: chat.key, revision: plan.revision, commandID: commandID, accepted: false)
            throw failure
        } catch {
            await settlePlan(scope: chat.id, key: chat.key, revision: plan.revision, commandID: commandID, accepted: false)
            throw error
        }
    }

    /// A journaled plan submission reached its end: accepted keeps the revision resolved and applies the mode the
    /// submission asked for; rejected frees the revision to be submitted again.
    func settlePlan(scope: String, key: ThreadKey, revision: String, commandID: String, accepted: Bool) async {
        guard let attempt = planAttempts[revision], attempt["command"].string == commandID else { return }
        if !accepted {
            planAttempts.removeValue(forKey: revision)
            resolvedPlans.remove(revision)
            await persistPlans(scope)
            return
        }
        let feedback = attempt["feedback"].bool
        let submitted = attempt["text"].string
        if let store, let draft = try? await store.get(PlanFeedbackDraft.self, bucket: "planFeedback", key: scope),
           draft.revision == revision, !feedback || draft.text == submitted {
            try? await store.remove(bucket: "planFeedback", key: scope)
        }
        if selected?.key == key {
            if let draft = planFeedback, draft.revision == revision, !feedback || draft.text == submitted { planFeedback = nil }
            planModeRevision &+= 1
            settings.plan = feedback
            settings.modeKnown = true
            pendingSettings = false
            if let store { try? await store.put(settings, bucket: "settings", key: scope) }
        } else if let store, let saved = try? await store.get(SendSettings.self, bucket: "settings", key: scope) {
            var updated = saved
            updated.plan = feedback; updated.modeKnown = true
            try? await store.put(updated, bucket: "settings", key: scope)
        }
    }

    /// A command that was settled by recovery (or a late receipt): a plan submission is confirmed or freed with it.
    func settlePlan(entry: OutboxEntry, accepted: Bool) async {
        guard let key = ThreadKey(encoded: entry.scope) else { return }
        let revision = planAttempts.first { $0.value["command"].string == entry.id }?.key ?? ""
        guard !revision.isEmpty else { return }
        await settlePlan(scope: entry.scope, key: key, revision: revision, commandID: entry.id, accepted: accepted)
    }
}
