# iPhone integration checkpoint

Date: 2026-12-01. Worktree: `C:\Users\82206\.codex\worktrees\apple-port\codex2`.

## Stash capture checkpoint

Native dictation now requests Speech/microphone permission on use and inserts recognized words at a rebased UIKit caret. Audio interruptions/backgrounding stop capture and retain files under the current note store until a permanent attachment is read back. Share-extension retries reuse the same note and accepted assets within that invocation, retry failed inputs independently, and reload widgets after saved changes. Nine pure recovery tests cover insertion anchors, accepted capture data and bounded reminder batches; they await CI.

Reminder scheduling replenishes elapsed batches while the app is active and on return. It reports the unscheduled remainder. Delivery beyond the currently queued batch while the app stays suspended remains a platform acceptance gap; this implementation does not establish full Android background-reminder parity. Speech, audio routes/interruptions and actual extension hosting require Apple runtime/device checks.

## Review corrections ready after 9832faa

This batch fixes the three independent recovery findings and consumes the parent's APNs payload `{aps,eventId,deviceId}`:

- Desktop followers use `threads/history/read` despite advertising metadata-only `thread/read`. Native reads fall back only for Android's supported unavailable codes (`native_history_unavailable`, `runtime_offline`, `runtime_unavailable`, `unsupported`, `-32601`). Fallback starts with a persisted cursor; a native pagination cursor is never forwarded. `HistoryReader.preferredSource` and `read` signatures remain available to the parent's child reader.
- A native snapshot now retains authoritative turn provenance even with no post-watermark events. Stale persisted text cannot replace confirmed native text or reopen a completed turn after disconnect. Provenance stays in cached rows until the persisted reader demonstrably catches up. Native older pages retain the same protection.
- `PocketStore.readDraft` returns text and revision in one SQLite transaction. Receipt admission advances a main-actor revision floor before cleanup suspends, so an already-read stale draft cannot be published after acceptance. Both ordinary and assistant composers use this path. Typing during restoration is retained and assigned a revision above the stored draft before saving.
- `PendingPushRoute.deviceID` survives cold persistence and buffering. Its exact pairing registration ID selects the origin from `PairedComputer.deviceID`; a supplied `computerID` must agree. Unknown or conflicting origins never resolve against the selected computer. Existing computer-scoped deep links remain compatible.

Nine core tests and three app-model tests were added for these changes. The core cases cover the desktop follower, all supported native fallback codes/cursor separation, unrelated failure propagation, native-to-stale-disk transition, atomic draft snapshots, two paired notification origins, mismatches, and cold/legacy route decoding. App tests deterministically place receipt cleanup between the atomic read and publication for both composers, plus typing during that interval. These tests are not yet executed. The parent reports all 58 core tests at 9832faa passed, including its six project tests; the in-progress changes in this list were excluded from that commit. Its app build reached the parent's PocketButtonStyle initializer error, which the parent owns and has corrected for the next batch.

Source checks passed for 14 owned Swift files (UTF-8, final newlines, no conflict markers or trailing whitespace), and scoped `git diff --check` passed. The parent-owned `createChat`/`projects` block was compared directly with HEAD and is unchanged. No Swift compiler is available locally.

Exact ready files for this batch:

```text
apple/Packages/PocketCore/Sources/PocketCore/HistoryRecovery.swift
apple/Packages/PocketCore/Sources/PocketCore/PocketStore.swift
apple/Packages/PocketCore/Sources/PocketCore/PushRecovery.swift
apple/Packages/PocketCore/Tests/PocketCoreTests/HistoryRecoveryTests.swift
apple/Packages/PocketCore/Tests/PocketCoreTests/RecoveryTests.swift
apple/Packages/PocketCore/Tests/PocketCoreTests/PushRoutingTests.swift
apple/ios/App/AssistantRepository.swift
apple/ios/App/Conversations.swift
apple/ios/App/DraftRestoration.swift
apple/ios/App/Mutations.swift
apple/ios/App/PocketModel.swift
apple/ios/App/PushDelegate.swift
apple/ios/App/WireConnection.swift
apple/ios/Tests/RecoveryModelTests.swift
apple/ios/IMPLEMENTATION-REPORT.md
```

`ConversationView.swift`'s brace fix was already committed by the parent in 9832faa. Parent-owned project creation, SubagentsView/child reader, Markdown/scoped media, icons/tutorial, DebugFixtures and UI screenshot tests are excluded from this list. Live broker fallback, interrupted writes, device notification delivery and actual simulator UI remain acceptance gates.

## Compiler checkpoint after 355b749 (brace fix integrated in 9832faa)

All 52 PocketCore tests (including recovery and the parent's Markdown tests) passed in `.local/apple-ci/iphone-355b749.log`. Device/simulator transport and the SQLite SDK link also passed. App module emission then failed because the attachment strip in `ConversationView.swift` lacked the closing brace for its horizontal `ScrollView`. The nested builder is now expanded and balanced. A full-file brace check verifies that all six View structs are top-level; scoped `git diff --check` passes. The parent must rerun Xcode to confirm app compilation and execute app/UI tests.

The parent committed `ConversationView.swift`'s compiler fix in 9832faa. The log also contains `PushDelegate` sendability warnings under Swift 5; they are Swift 6 migration work, not the reported build failure.

## Recovery checkpoint integrated in 355b749

The recovery changes below add 26 PocketCore test methods and four app-model test methods. The core tests now have passing Mac CI evidence; app-model execution awaits the app build. The original 19 PocketCore tests first passed in `.local/apple-ci/46626148950.log`. That run includes the corrected Stash tag fixture from `44acab4`: literal `&amp;#no` contains the tag `no`, while `&#no` does not. Production tag parsing is unchanged.

The parent built the real device/simulator transport XCFramework at `66254cf`. Xcode then failed linking PocketCore against Homebrew's macOS SQLite dylib (`.local/apple-ci/iphone-66254cf.log:2448`). `Package.swift` now enables `pkgConfig: "sqlite3"` only on Linux; Apple uses the existing `shim.h` (`#include <sqlite3.h>`) and module map (`link "sqlite3"`) against the selected SDK. Neither CSQLite file needs an absolute path or an edit. The parent must rerun Xcode to establish the link and app/extension compilation result.

### Implemented recovery changes

- History uses persisted reads for desktop followers and native reads for capable CLI runtimes, with the explicit unavailable-code fallback above. Catch-up reads reach an overlapping turn; older pages preserve current turns. Native snapshots replay events after their watermark. Pages with differing native watermarks use one full native snapshot. Unfenced persisted reads overlay authoritative turns in their original order; a terminal record can settle a missed completion only when it contains every observed item and text prefix. Provenance survives cache reload. Already-included queued events do not append twice, completed rows reject late starts/deltas, and sync replies cannot regress a newer cursor.
- `thread/edit/status` reconciles crash-interrupted revert/send stages with exact runtime/thread/token identities. Reverted evidence settles its command; unknown sends remain blocked. Sent edits finish; expired credentials retain the draft. Finished-token records prevent delayed saves from restoring a completed editor. Restored/reconnected edits require status before submission.
- Drafts and command receipts carry revisions. Acceptance clears matching persisted and displayed drafts, preserves text typed again at a newer revision, and fences delayed saves. Accepted receipts are revisited after restart. Assistant waiting messages preserve the original draft separately from trimmed wire text. `commands/status` remains a read with the selector in params and no mutation ID; absence never permits replay.
- APNs registration renews after 20 days on a foreground connection, before the gateway's 30-day expiry. Token/environment changes renew as well. Registration remains gated by `push.apns.v1` and configured `push/status`. Cold-launch tokens, notification routes and note opens wait for model initialization. Push routes persist until resolved; computer identity and a newer tap are preserved across asynchronous resolution.
- Authenticated hello, P2P hello and `routes/list` directories update Keychain while retaining credentials, certificate pin and SSH configuration. Empty directories retain the last usable endpoints. Settings loads actual devices, confirms revocation, sends `devices/revoke`, validates its receipt, and handles revocation events including this iPhone.

### Exact ready files (paths relative to the worktree)

```text
apple/Packages/PocketCore/Package.swift
apple/Packages/PocketCore/Sources/PocketCore/CommandRecovery.swift
apple/Packages/PocketCore/Sources/PocketCore/EditRecovery.swift
apple/Packages/PocketCore/Sources/PocketCore/HistoryRecovery.swift
apple/Packages/PocketCore/Sources/PocketCore/PushRecovery.swift
apple/Packages/PocketCore/Sources/PocketCore/RouteDirectory.swift
apple/Packages/PocketCore/Sources/PocketCore/PocketStore.swift
apple/Packages/PocketCore/Sources/PocketCore/Timeline.swift
apple/Packages/PocketCore/Tests/PocketCoreTests/HistoryRecoveryTests.swift
apple/Packages/PocketCore/Tests/PocketCoreTests/RecoveryTests.swift
apple/Packages/PocketCore/Tests/PocketCoreTests/RouteDirectoryTests.swift
apple/ios/App/AssistantRepository.swift
apple/ios/App/CodexPocketApp.swift
apple/ios/App/Conversations.swift
apple/ios/App/DeviceDirectory.swift
apple/ios/App/Mutations.swift
apple/ios/App/PocketModel.swift
apple/ios/App/PushDelegate.swift
apple/ios/UI/ConversationView.swift
apple/ios/UI/SettingsView.swift
apple/ios/Tests/RecoveryModelTests.swift
apple/ios/IMPLEMENTATION-REPORT.md
```

The parent separately owns `PocketKit.swift`, `TutorialView.swift`, `MarkdownView.swift`, `PocketSymbols`, `Markdown.swift`, `MarkdownTests.swift`, generated PocketIcons and their extraction script. Those changes are excluded from this owner's ready list and validation claims.

### Evidence and remaining checks for this batch

Windows checks inspected the 20 owned implementation/test Swift files for UTF-8, final newlines, conflict markers and trailing whitespace. Scoped `git diff --check` passed. Payloads and identities were compared with the current broker, Android repository and transport validators. The new fake-transport tests cover history read pagination, changing snapshot fences, wrong-thread rejection, read-only receipt/edit recovery and uncertain outcomes. SQLite tests cover draft revisions, delayed editor saves and atomic command claims. App-model tests cover displayed draft cleanup and queued events already included in a snapshot.

Core Swift compilation and tests passed in 355b749. App-model tests, live broker reconnect/edit/device scenarios, notification entitlement/delivery, and simulator screenshots remain pending. Renewal runs when the app reconnects in the foreground; an app unused past gateway expiry cannot renew itself. Legacy cached rows predating observed-turn metadata cannot reconstruct which completed rows originally arrived live. All other parity gaps remain in the matrix below. No commits or pushes were made by this owner.

## Integration entry points

- XcodeGen specification: `apple/project.yml`; project `CodexPocket.xcodeproj`; scheme `CodexPocket`.
- iOS 18+, SwiftUI/UIKit, Swift language mode 5 with targeted concurrency checking. Native iPhone app only; no on-phone Codex executor.
- Targets: `CodexPocket`, `PocketWidgets` (home-screen widget and iOS 18 Control Center control), `PocketShare`, `PocketAppTests`, `PocketUITests`.
- Local packages: `Packages/PocketCore` product `PocketCore`, and coordinator-owned `Transport` product/module `PocketWire`. The app imports the generated wrapper, rather than linking the XCFramework without its Swift layer.
- App bundle `dev.codexpocket.ios`; extensions `.widgets` and `.share`; App Group `group.dev.codexpocket.ios`. Team is `$(POCKET_DEVELOPMENT_TEAM)`.
- Debug APNs payload environment `sandbox`, entitlement `development`; Release payload/entitlement `production`. The Info.plist key is `PocketAPNsEnvironment`.
- The generated `ios/Resources/LinuxRuntimes` resource is a folder reference, preserving `<architecture>/...`. SSH defaults to `Bundle.main.url(forResource: architecture, withExtension: nil, subdirectory: "LinuxRuntimes")`. Files import is an optional override. Rust verifies the bundle before remote preparation.
- The coordinator reports the staged bootstrap is RC47. Its signature establishes trust, not version parity with the current app. The parent's matching-version archive gate remains required.
- Parent entry point already present: `scripts/apple/test-ios.sh` (PocketCore tests, runtime staging, transport build, XcodeGen, simulator tests and `.xcresult`).

## Source checks actually performed

The Windows host has no Swift compiler, Xcode, simulator or Apple hardware. No Swift tests, app build, simulator launch, camera, APNs, SSH or live broker scenario was executed by this owner.

At initial checkpoint `f92b858`, executed Python checks against the effective files:

- Parsed `project.yml`; verified project/scheme name, five targets, required source paths, and `PocketWire` local package path.
- Parsed app asset JSON and `PrivacyInfo.xcprivacy` as a plist.
- Verified the generated icon is opaque RGB, 1024 × 1024. Viewed the actual PNG; it is Pocket's dark tile, white pocket and prompt/cursor drawing.
- Checked all owned Swift files for conflict markers and final newlines.
- Counted 41 Swift files, 19 PocketCore test methods, 4 app unit test methods, 6 UI tests and 10 named screenshot attachments.
- `git diff --check` returned success, but these source directories were still untracked, so that command does not validate their diff. The explicit file checks above did inspect them.

No commits, pushes, descendant agents, Android edits, transport edits or macOS-owner edits were performed.

## Implemented source flows

### Connection, identity and storage

`WireConnection.swift` creates a generated `PocketClient` per connection generation. Blocking connect/request/event/disconnect/SSH/P2P calls run in detached tasks. Requests and event polling can execute independently. Identity is checked after `hello`; late replies are rejected when the connection generation changes.

QR camera capture and pasted JSON pairing validate version, expiry, room, phone token and certificate pin shape before Rust performs route/pin validation. `pair` sends the Android fields `pairingToken`, `deviceId`, `deviceName`; paired connection configuration and returned device credentials are stored in device-only Keychain. Multiple paired computers can be selected or forgotten.

SSH supports password and PEM/private-key passphrase, an unauthenticated host-fingerprint probe, explicit fingerprint confirmation, host inspection, signed-bundle preparation and pairing. The saved `ssh.backendPort` is derived from the returned `kind: lan`, `tls://...:<port>` route, including reuse of an installed host on a different port. The SSH target stays inside the Keychain connection record.

Settings exposes P2P migration. It creates a new client, verifies its returned `hello`, obtains a sync baseline, then adopts it and disconnects the old route. A failed candidate is disconnected and the prior route retained. This path has not been exercised against the real transport.

`PocketStore` is an actor-backed SQLite store using WAL, full synchronization, bound SQL parameters, App Group storage and after-first-unlock file protection. It stores cached directories/timelines/assistant state, drafts, selections, command journals, notes and relative attachment files. A command is atomically claimed as submitted before dispatch. Restart converts interrupted submitted commands to unknown. Unknown/submitted commands are only queried through `commands/status`; they are not replayed. Assistant waiting messages have never been dispatched and can drain after a matching conversation becomes ready. Receipt cleanup compares the original draft before removing persisted text.

### Sessions and conversations

- Remote computer selection, directory search, archive filter, project-folder filter, cursor pagination, local pins, cached directory display, rename and archive/unarchive.
- Existing runtime selection, `runtime/ensure` with `source`, existing project list selection and `thread/start`, followed by exact thread readback.
- Composite identity contains computer/config store/native thread ID. Drafts and cached history use that identity.
- Persisted `threads/history/read` pages and older-history loading; native `thread/read` fallback. Incoming `codex/event` envelopes use per-runtime epoch/sequence validation; duplicate/gap paths are explicit.
- History caches remain visible during connection recovery. The offline wording waits eight seconds. Foreground reconnect continues with bounded backoff.
- Streaming agent text, public reasoning summaries, tool details, command output, file-change diffs, projected remote media. Private reasoning content is never used as the display source.
- Markdown headings, inline Markdown, blockquotes, fenced code with copy, horizontally scrolling code/diffs and simple table-text presentation.
- Ownership readback through `thread/access/read` before ordinary writes; desktop/CLI handoff controls use `thread/access/update`.
- Model/effort catalogs; Plan and Fast controls gated by advertised modes/model/runtime fields. Known versus unknown defaults are retained, including explicit departure from Plan and Fast.
- Text/image attachment input, send, active-turn queue, immediate steer, stop, queue text editing preserving nontext inputs, deletion, reorder, and steering a queued entry before removing it.
- Command/file approvals honor advertised decisions. `item/tool/requestUserInput` renders options, free text and secret fields and submits answers using `approvals/respond`.
- In-bubble editing uses `thread/edit/prepare`, exact identity/token/version validation, `thread/edit/revert`, then `turn/start` with `preparedInput`. Edited text and the reverted state are durable. If the original row disappears, the editor appears at the transcript tail.
- Subagent directory rows and project file browsing/text reading are navigable.

### Assistant

- Main conversation and old-message pagination, greeting/starters, live coordinator text/activity, retained messages and preparation-failure guidance.
- Identity menu links to tasks/plans, schedules, artifacts, memories, conversation history and settings.
- Conversation creation starts immediately; a separate history action accepts a custom folder. Conversation selection scopes drafts and stream state.
- Known-assistant offline messages remain waiting in SQLite and drain after fresh matching runtime/conversation readiness. Unknown outcomes remain blocked and are not automatically retried.
- Assistant acceptance requires echoed command ID, boolean `accepted`, compatible status and no error; a successful transport return alone is insufficient.
- Recent final retained handoffs use the Android offer shape (`resume_original_handoff`, expected generation and matching message IDs) and a one-day age limit. Older offers remain explicit user actions.
- Task list/detail, status filter, process/result display, pause/resume/retry, explicit merge/discard confirmation, assistant questions and approvals.
- Schedule creation supports Once/Daily/Weekly/Interval with timezone transition data. Existing schedules can pause/resume/run/delete. New schedules currently request read-only execution.
- Artifact text/link display, share, file download with exact version/identity/offset/size checks and the broker-required SHA-256 transfer verification, then native Quick Look.
- Memory add/edit/delete/undo. Settings patch personality/tone/catchphrase/timezone/notification preferences/permission mode and advertised task/coordinator model choices. Full access requires a concrete confirmation.

### Stash

- Inbox groups pinned/today/yesterday/recent/older; finished fold, search, tags and unfinished-task filter.
- One-line quick capture; checklist mode and `[]` prefix; tasks live in Markdown, not a second store. A note consisting entirely of tasks completes with its last task and reopens when unticked.
- Card checkbox and card-body actions are separate; long press/multiselect, local pinning, deletion with five-second undo.
- Native text editing with per-line task controls, attachment blocks, an optional full Markdown editor and list continuation for task fields.
- Images/documents/audio attachments are relative note paths. File names are sanitized, size bounded, and traversal rejected. Recording uses AAC `.m4a`; audio playback and Quick Look are native.
- Note/task reminders through local notifications, complete/one-hour-later actions, and schedule reconciliation. Already scheduled/delivered reminders are not repeatedly re-enqueued by every note refresh.
- Draft references stay `[Stash #N]`; whole-token deletion is handled in the UIKit composer. Sending adds title/body in Android's wire form. Sent messages strip the carried body and offer a note preview/editor link.
- Stash-to-assistant handoff fills the assistant composer with the token; it does not send without the user's tap.

### System entry and appearance

- Home-screen widget reads the actual App Group inbox and can toggle an identified task with App Intents.
- Control Center and shortcut intents open capture/assistant; a text capture intent writes real notes.
- Share extension accepts text, URL, image and file inputs into the real store. Errors are visible; no production sample notes are created.
- APNs registration requires `push.apns.v1`, `push/register` and configured `push/status`; old Huawei-only helpers do not receive an iPhone token. Failure to configure push does not stop foreground use.
- Notification event IDs resolve through the authenticated broker; deep links open bounded local destinations/conversations rather than accepting executable RPC methods.
- Pocket light/dark palette, native typography/Dynamic Type, section/card controls, brand drawing, assistant face, quiet progress, native sheets/navigation and zoom navigation. Reduced motion/low-power/high-contrast checks cover custom animated controls; broader motion parity is still incomplete.
- Tutorial, appearance settings and an opaque App Store-sized icon.

## Tests prepared for CI

PocketCore tests cover pairing rejection, composite identities, duplicate/gapped events, summary-only reasoning, send/steer/queue payloads, explicit Plan/Fast defaults, media offsets/identity, interrupted journal recovery, same-scope uncertainty, preserving a newer draft, attachment traversal, fenced task parsing, task-only completion, reference handoff, tags, assistant receipt admission, APNs capability/environment gating, SSH reused backend port, retained-handoff eligibility and timezone/DST serialization.

App unit tests cover APNs build configuration, composer admission without ownership, absence of an on-phone runtime and staged signed Linux bundle hierarchy. The last test intentionally fails when staging is omitted.

UI tests capture first run, pairing, conversation, code, approval, Stash inbox, Stash editor, assistant, assistant overview and settings. Each attachment uses `.keepAlways`. Fixtures exist only inside `#if DEBUG` and only after `--ui-fixture`; fixtures use a temporary database and do not connect or touch Keychain. The fixture Stash test performs capture and opens the saved note. Other fixture tests establish navigation/render checkpoints, not remote behavior.

The parent must inspect the resulting `.xcresult` screenshots. No screenshot of the actual iOS interface has been seen on this Windows host.

## Remaining gaps against the acceptance matrix

| Acceptance area | Remaining functionality / quality gap | Next owner and evidence needed |
|---|---|---|
| Pairing/transport | No Bonjour/mDNS route discovery. P2P is an explicit settings action rather than automatic selection. New route persistence and revoke UI need live broker/Keychain checks. SSH host-key change/error recovery and reconnect after address changes need live checks. | iPhone owner after compile; coordinator supplies transport/device fixtures and current signed Linux release. |
| Sessions/projects | Directory creation, project registration/reuse, association materialization and exact readback are implemented; six core tests passed at `9832faa`. Directory pinning remains local. Runtime availability/ensure and cold-history takeover require broker acceptance checks. | Parent runs UI/live Windows/macOS/Linux session scenarios. |
| Subagents | Collaboration records now reconstruct scoped children; a dedicated reader owns child history/media without replacing the parent selection, draft or approvals. Core roster and parent-draft UI regressions are prepared in `7a4db06`. Live child ownership/history remains unverified. | Parent runs core/UI tests and live child-reader acceptance. |
| Streaming/history | No measured-row settling equivalent to Android; no saved scroll anchor/minimap. Core merge, overlap and terminal-event tests passed; app-model event-boundary tests await execution. Live broker gaps, runtime changes and remote rollback need acceptance checks; legacy caches lack observed-turn metadata. | Parent runs app tests; iPhone owner handles failures and live streaming acceptance. |
| Markdown/media | Native headings, lists, quotes, tables, fenced code highlighting and standalone HTTP(S) Markdown images are implemented; seven parser tests passed. Math, embedded inline images, code review comments and image-expiry renewal remain open. Media reads need owner/connection renewal tests. | Parent owns renderer/icon changes and screenshot checks; live media acceptance remains open. |
| Composer/policy | Stash tokens are styled literal tokens while editing, not Android's inline bulb/title presentation; caret exclusion inside tokens is incomplete. No native file/skill/plugin reference catalog picker. No conversation permission-preset/configuration editor. Fast/settings selection requires live broker validation. Queue, edit and receipt recovery have no executed tests yet. | iPhone owner; actual payload/typecheck and live action checks. |
| Uncertain edit/send recovery | Core recovery/SQLite tests passed; app-model draft cleanup and real interrupted writes remain pending. Expired edit credentials retain the draft for manual reconciliation. Attachment expiry and accepted-send attachment cleanup after a crash still need recovery work. | Parent runs app tests/Xcode; iPhone owner handles concrete failures and attachment recovery. |
| Assistant setup/overview | Preparation is currently explicit rather than automatic first-open preparation. No full app-consent/recovery inventory, member/group views, delivery routing or task-memory controls. Model effort selectors and default-folder settings are absent. Assistant attachment uploads are absent. | iPhone owner; Android parity scenarios and broker fixtures. |
| Assistant tasks/schedules | Existing schedule editing, write-authorized workspace selection, missed-run policy, schedule run history and task continuation UI are absent. Schedule timezone transitions use Foundation's DST API and need comparison with Android's full zone-rule contract. | iPhone owner; schedule/readback tests. |
| Stash editing | Native caret-based dictation and per-line editing are implemented but IME, multiline selection and attachment placement need inspection. Not a full Markdown block editor. Stash AI organization, note-to-note links and a handoff picker to arbitrary conversations remain absent. Card preview needs attachment-path cleanup. | Parent/owner run simulator/device editor checks. |
| Stash reminders/audio | Interrupted recordings are retained until saved. Reminders use bounded batches and replenish while active/on return; notifications beyond the queued batch are not guaranteed while suspended. Notification delivery, permission denial, overdue batches, DST/time changes and audio interruptions require device checks. | Parent and real iPhone acceptance. |
| Extensions | Share retries keep one note and reuse accepted assets within the current extension invocation; successful writes reload widgets. Widget/control/share hosting, App Intent routing and actual extension execution remain unverified. | Parent runs Xcode and extension/device scenarios. |
| APNs/deep links | Renewal and cold-launch buffering are implemented; APNs registration, rotation, foreground/background delivery and routing need device/account validation. Renewal needs a foreground connection before expiry. No service extension is included. | Parent APNs provider owner + iPhone owner + signed device build. |
| Visual/motion | Parent owns current PocketKit, glyph, tutorial and Markdown improvements. No actual iOS render has been reviewed by this owner. Sending flight, source-picture morph, sliding selections and list-arrival parity remain open. Keyboard, landscape, large type, VoiceOver and reduced-motion screen behavior remain unverified. | Parent reviews `.xcresult` and its owned visual files; iPhone owner fixes findings in other screens. |
| Cross-platform/release | No iPhone↔Windows/macOS/Linux flow executed. Staged Linux RC47 is trusted but not current-version parity. Apple signing, APNs entitlement, TestFlight installation, upgrade persistence and App Store review/privacy questionnaire are pending. Privacy manifest declarations require release review of dependencies and actual data handling. | Parent/release owner with Apple tools/account/hardware. |

## Immediate handoff

1. Parent batches the 15-file review-correction list with its integration changes and reruns macOS CI using `CodexPocket`.
2. Return Swift compiler/XcodeGen/extension diagnostics in this owner's files to the iPhone owner. Parent handles diagnostics in its explicitly owned visual/Markdown files. Windows source checks cannot establish API/type correctness.
3. After compilation succeeds, run the prepared tests and inspect the ten retained UI screenshots, then return concrete failures and the selected parity gaps for continued implementation.

All 52 core tests at 355b749 have passing Mac evidence. App/model/UI execution and each remaining acceptance row still need their corresponding evidence.
