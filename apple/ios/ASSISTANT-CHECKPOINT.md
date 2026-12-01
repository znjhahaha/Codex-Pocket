# Assistant continuation checkpoint

2026-12-01. Shared worktree `C:\Users\82206\.codex\worktrees\apple-port\codex2`.

This is a source checkpoint for the coordinator's next Apple CI batch. The prior Assistant checkpoint was adopted and pushed by the coordinator. The new folder/expired-schedule continuation below has not been compiled or executed on this Windows host. The coordinator owns `IMPLEMENTATION-REPORT.md`; this scoped record supplies its Assistant changes without replacing those edits.

## Rust retained one-shot repair: validated handoff

The iPhone source continuation was adopted as `52f224c`. Its adjacent broker fix is now ready in these four files:

```text
crates/agent/src/assistant_product.rs
crates/agent/src/assistant_product/tests.rs
crates/agent/src/assistant_product/tests/schedule_edits.rs
apple/ios/ASSISTANT-CHECKPOINT.md
```

The worker retains a schedule's existing host-authored zone rules only when an update keeps its `Once.at_ms` exactly and supplies the identical timezone name. It continues to derive directory/write scope from the original schedule and revalidate the project before updating. `AssistantService.update_schedule` still validates the entire spec and authority, persists the edit, and computes `next_ms` as `None` for the completed one-shot. Client-supplied zone coverage is ignored.

Retaining the original rules is the narrower contract than recomputing around an old timestamp: a fixed instant needs no new civil-time resolution, and its stored rules already validate that instant. Widening generated coverage for all edits would also admit newly selected old dates. Changed instants, timezone names (including equivalent aliases), recurring kinds and new schedules therefore continue to use current host-generated coverage. A missing/malformed name cannot activate retention even when the stored name is the default.

The first product-worker regression reproduced `Invalid one-shot time` before the fix. After the correction, the following command passed **22 tests, 0 failed**, including five new regressions:

```powershell
$env:CARGO_TARGET_DIR='E:\cp-build\apple-port-client'
cargo test -p pocket-agent --lib schedule -- --nocapture
```

The new cases create and execute a real persisted schedule through the product Actor using the existing fake native RuntimeIo, complete its task, advance 450 days beyond its original coverage, then edit it under both `skip` and `run_once`. They check exact timestamp/zone/directory/writes, updated prompt/policy, `next_ms: null`, unchanged task/run history, duplicate command receipts, worker restart and no extra `turn/start`. Negative cases cover changed old timestamp, changed/unknown/equivalent timezone names, new schedules with old dates, missing/malformed default-zone names, widened writes and revoked project authority. An injected phone directory cannot replace the existing root. Explicit future dates and recurring schedules read back freshly generated host rules.

The same focused run passed existing DST gap/fold, coverage, offline-miss, failed-save, schedule receipt, source-permission, general-workspace and conversation-scope cases. Scoped diff checks passed. These are executed Rust product/service contracts with fake native execution; physical iPhone-to-host scheduling and the newly pushed Swift/UI batch still use the coordinator's CI/live acceptance gates. No commit or push was made by this owner, and no Swift UI files were changed during this Rust repair.

## Latest continuation: default folder and expired one-shots

Settings now opens a native default-folder editor. It displays only the computer's existing `defaultFolder`, accepts an explicit Windows/POSIX absolute local path and forwards the user's exact text through `assistant/prepare` with `scopeId` and no `runtimeId`. It rejects relative/network/parent-traversal/control-character paths before dispatch. The host still owns filesystem existence, permissions, canonicalization and symlink checks. The existing per-conversation folder flow is unchanged.

Saving uses the existing durable Assistant journal and one write followed by a fresh `assistant/read`. Success requires the same host, generation and Assistant identity, plus an exact folder match under the existing remote path comparison (Windows slash/case/trailing-separator equivalence; POSIX case retained). A runtime adopted during preparation is allowed within that profile. The editor remains open on mismatched or uncertain results and offers a read-only result check, with no automatic resubmission. It can recover an unresolved folder request from the journal when reopened. Even a prepare refusal may have saved the folder before host startup failed, so that path also remains a readback operation.

An existing one-shot whose timestamp and timezone name were not changed now retains its exact integer `at_ms` and original zone rules when changing prompt or missed policy. It never substitutes the current time or reschedules itself. Explicit date/timezone changes still use the future-date validation; retained edits still validate the prompt and original write scope. The editor explains the retained time and has a keyboard dismissal action.

The broker coverage dependency is resolved by the validated Rust repair above: unchanged old one-shots retain their original rules and remain unscheduled, while changed dates/zones continue through current coverage validation.

Seven new core tests cover exact old/recent timestamp and zone preservation, explicit date/zone changes, prompt validation, remote path handling, one-write/read ordering, runtime adoption, unknown-write handling, and stale/foreign/mismatched readback. One app test covers preparation runtime adoption versus changed profile/host/generation. Three UI cases cover successful folder readback, mismatched folder readback and expired prompt/missed-policy editing, with five `.keepAlways` screenshots. An isolated `#if DEBUG` fixture extension requires both the existing explicit UI fixture and `--assistant-controls-fixture`; it adds no production data and leaves shared `DebugFixtures.swift` untouched. The fixture uses a six-hour-old one-shot within the current broker coverage and asserts that its timestamp, zone and writes stay exact.

Executed checks for this continuation: scoped `git diff --check` and lexical/content checks for the eleven changed/new Swift sources passed. No unchanged prior checks were rerun. Swift compilation, the seven core/one app/three UI cases, screenshot inspection and real host filesystem behavior remain for CI/live acceptance.

Exact files changed for this continuation:

```text
apple/Packages/PocketCore/Sources/PocketCore/Assistant.swift
apple/Packages/PocketCore/Sources/PocketCore/AssistantActions.swift
apple/Packages/PocketCore/Tests/PocketCoreTests/AssistantFolderScheduleTests.swift
apple/ios/App/AssistantOperations.swift
apple/ios/App/AssistantRepository.swift
apple/ios/App/AssistantControlsFixtures.swift
apple/ios/UI/AssistantPages.swift
apple/ios/UI/AssistantView.swift
apple/ios/UI/AssistantFolderView.swift
apple/ios/Tests/AssistantRecoveryTests.swift
apple/ios/UITests/AssistantFlowUITests.swift
apple/ios/ASSISTANT-CHECKPOINT.md
```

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

Default-folder selection is **available remotely** through `assistant/prepare` or `assistant/enable` with `folder`, followed by `defaultFolder` in the snapshot. `broker_assistant/storage.rs::assistant_storage_phone_folder_contract_preserves_old_requests` explicitly covers the phone contract. The latest continuation adds the explicit settings editor described above; preparation without a user-supplied folder never acquires one automatically. The existing per-conversation folder flow is unchanged.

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
| Past one-shot schedules | iOS preserves the exact old date for prompt/policy edits. The Rust correction passed both missed-policy, restart, no-replay and authority regressions; physical iPhone-to-host execution remains untested. |
| Workspace permissions | Live source-generation changes, remote permission revocation between proof and broker execution, and another client editing a schedule require broker acceptance checks. The broker remains authoritative. |
| Models | Published model/effort validation and settings readback are implemented; a real provider catalog and inherited-default changes still need execution. |
| Task continuation | Attachments and artifact-version follow-up are absent. Continuation currently requires an online ready task read before entering its waiting outbox; offline task submission is not exposed. |
| Task memory | Reads and toggle payloads are implemented. Historical operations absent from the snapshot cannot contribute usage labels; full remote task-memory lifecycle remains untested. |
| Setup/settings | Default-folder settings UI and exact readback are implemented but await CI/live validation. Full app-consent/recovery inventory, members/groups and delivery routing remain absent. Existing per-conversation folder selection remains available. |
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
