# Assistant continuation checkpoint

2026-12-01. Shared worktree `C:\Users\82206\.codex\worktrees\apple-port\codex2`.

This is a source checkpoint for the coordinator's next Apple CI batch. The new code and tests have not been compiled or executed on this Windows host. Earlier parent-reported passing core/app results do not cover this batch. The coordinator is concurrently updating `IMPLEMENTATION-REPORT.md`; this scoped record supplies its Assistant changes without replacing those edits.

## Implemented flows

- **Existing schedules:** edit prompt, recurrence, date/time, weekday, timezone and `skip`/`run_once` missed policy. Updates retain the schedule's original directory and write authority; no source-project selectors are added. Unchanged intervals retain their anchor and exact interval, including subminute intervals created by another client. The update reads back prompt, recurrence, directory, writes and missed policy.
- **Schedule workspace selection:** new schedules default to the Assistant's own workspace. The UI correctly explains that the backend permits writes there. An external project comes from an online, matching computer/runtime/store conversation. Selecting it reads `assistant/project/read`; the exact seven-field proof must match that selection. External writes require an explicit confirmation and a second proof read on Save. This flow never requests new project permission. Existing schedules keep their original workspace.
- **Execution history:** schedule runs display due time in the schedule timezone, manual execution, skipped/outcome status and links to their task/result. Records come from `scheduleRuns` with the broker's snake-case fields.
- **Task and coordinator model/effort:** separate menus use advertised model names and effort values, including supported alias fields. Coordinator inheritance follows the service settings contract. Model selection clears only the same role's unsupported explicit effort. Incompatible inherited choices are refused rather than silently changing the other role. Narrow settings patches are read back after journaled dispatch.
- **Task continuation:** each task has a persistent composer, scoped by computer, Assistant identity, original conversation and task ID. Submission rereads the original conversation and task; it requires explicit `reconciliation_required: false`. The send carries `taskId`, original `conversationId`, runtime and scope, without external-project acquisition fields. The existing waiting outbox sends it once when its original target is ready. Waiting entries can be withdrawn; rejected entries can be retrieved; uncertain entries remain unresolved and are never replayed.
- **Task draft recovery:** atomic text/revision reads are checked against both the existing in-memory acceptance floor and durable send entries before publication. A crash after enqueue but before draft cleanup cannot reoffer the same text. Higher-revision typing survives; retrieved or withdrawn text receives a new revision. The main Assistant composer is not used as this task's draft.
- **Task memory:** controls use `assistant/task/memory` and read back the disabled-task list. A continuation inherits a disabled ancestor; its UI links to that original task. Used memories join `memoryUsage` through execution operation IDs, deduplicate within the task and exclude other tasks.
- **First-open preparation:** only the visible Assistant tab, an online connection, advertised `assistant/prepare`, and a fresh read with safe idle/disabled state can initiate it. Existing preparation journal entries suppress automatic repeats. `assistant/prepare` omits the broker-forbidden `runtimeId`; it retains `scopeId`. Preparation/reconnection stays quiet for six seconds, then shows a small arrival line; backend failure cards remain the route for required computer actions.
- **Scope and connection changes:** Assistant control writes use the existing SQLite outbox and shared dispatcher with scope/connection checks around the pre-dispatch store awaits. A never-dispatched row is cancelled if selection changes there. Readbacks and forms check captured computer, runtime, identity, conversation and generation. Waiting task sends check their original runtime/conversation/task again before dispatch. No transport or shared mutation implementation was changed in this batch.

## Protocol findings

The Android callers and Rust producer were read directly: `AssistantPresentation.kt`, `AssistantProjectRead.kt`, `AssistantProduct.kt`, `AssistantSchedulesPage.kt`, `AssistantTaskPages.kt`, `AssistantModelPanel.kt`, `AssistantSettingsPage.kt`, `AssistantPresence.kt`, `broker_assistant.rs`, `broker_assistant/storage.rs`, `assistant_product.rs`, `assistant_product/conversations.rs`, and the Assistant service/settings/model-capability files.

Default-folder selection is **available remotely** through `assistant/prepare` or `assistant/enable` with `folder`, followed by `defaultFolder` in the snapshot. `broker_assistant/storage.rs::assistant_storage_phone_folder_contract_preserves_old_requests` explicitly covers the phone contract. This batch preserves optional `folder` forwarding for explicit preparation callers, but adds no default-folder settings control; preparation without a user-supplied folder never acquires one automatically. The existing per-conversation folder flow is unchanged.

Schedule timezone rules are recomputed by the host from `spec.zone.name` (`assistant_product.rs::zone_rules`). The client still supplies its existing zone object; exact transition equality is not a readback requirement.

## Verification prepared and performed

- Fourteen new PocketCore cases cover schedule authority/cadence/weekday/missed policy, exact permission proof and runtime binding, own-workspace payload, model inheritance/catalog validation, original task targeting, memory inheritance/operation attribution, draft transfer recovery, safe preparation and stale context.
- Three new app-model cases deterministically cover a task receipt between atomic read and publication, restart after enqueue before cleanup, and hidden-tab preparation suppression. These use the real SQLite store with temporary directories; they do not need a remote connection.
- One new UI test uses the existing debug-only Assistant fixture, types a task follow-up, leaves and reopens the task, and verifies its restored text. It captures two screenshots as `XCTAttachment` with `.keepAlways`. Existing fixture sources and parent-owned UI tests are untouched.
- Executed locally: scoped `git diff --check`, plus UTF-8, final-newline, trailing-whitespace, conflict-marker and lexical string/comment/bracket checks for the ten Swift files. These checks passed. They do not establish Swift type correctness, broker behavior or visual quality.
- Not executed here: Swift tests, Xcode compilation, simulator test/render, live schedule/task writes or real network interruption. The parent should run the normal `scripts/apple/test-ios.sh` path and inspect the new `.xcresult` screenshots.

## Remaining gaps against Assistant acceptance

| Area | Remaining gap or unchecked behavior |
| --- | --- |
| Schedule creation | The broker create reply contains only acceptance/command ID, not the generated schedule ID. The list is refreshed, but creation is not verified against one exact returned ID. |
| Past one-shot schedules | Editing requires a future date under the existing 400-day picker validation. Changing only the prompt/missed policy of an expired one-shot while retaining its old date remains unsupported. |
| Workspace permissions | Live source-generation changes, remote permission revocation between proof and broker execution, and another client editing a schedule require broker acceptance checks. The broker remains authoritative. |
| Models | Published model/effort validation and settings readback are implemented; a real provider catalog and inherited-default changes still need execution. |
| Task continuation | Attachments and artifact-version follow-up are absent. Continuation currently requires an online ready task read before entering its waiting outbox; offline task submission is not exposed. |
| Task memory | Reads and toggle payloads are implemented. Historical operations absent from the snapshot cannot contribute usage labels; full remote task-memory lifecycle remains untested. |
| Setup/settings | Default-folder settings UI, full app-consent/recovery inventory, members/groups and delivery routing are absent. Existing per-conversation folder selection remains available. |
| Automatic arrival | No live first-install/profile-change/host-start scenario has run. Silent transient handling and backend failure-card timing need simulator/broker review. |
| UI quality | Schedule editor/history, model menus and task memory have no inspected simulator render from this batch. Large type, keyboard behavior, VoiceOver and reduced motion remain acceptance checks. |
| Shared recovery | Assistant writes continue through the shared dispatcher. No new broad replay/retry policy or transport fixture was introduced; real route migration during these writes still needs integration evidence. |

## Exact ready files

```text
apple/Packages/PocketCore/Sources/PocketCore/Assistant.swift
apple/Packages/PocketCore/Sources/PocketCore/AssistantActions.swift
apple/Packages/PocketCore/Tests/PocketCoreTests/AssistantActionsTests.swift
apple/ios/App/AssistantRepository.swift
apple/ios/App/AssistantOperations.swift
apple/ios/UI/AssistantPages.swift
apple/ios/UI/AssistantView.swift
apple/ios/UI/AssistantTaskControls.swift
apple/ios/Tests/AssistantRecoveryTests.swift
apple/ios/UITests/AssistantFlowUITests.swift
apple/ios/ASSISTANT-CHECKPOINT.md
```

The parent owns the next commit, CI run and integration into `IMPLEMENTATION-REPORT.md`/`ACCEPTANCE.md`. This owner stops edits at this checkpoint. No commit or push was made.
