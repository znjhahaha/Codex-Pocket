# iPhone integration checkpoint

Date: 2026-12-01. Worktree: `C:\Users\82206\.codex\worktrees\apple-port\codex2`.

## CI update after checkpoint f92b858

The parent ran macOS arm64 CI, log `.local/apple-ci/46624975284.log`: PocketCore compiled and 18 of 19 tests passed. The sole failure was `StashTests.testQuickCaptureAndTagsPreserveAttachments`, line 28. The test incorrectly expected `&amp;#no` to be excluded; Android and Swift both treat the semicolon before `#no` as a valid tag boundary. The assertion now tests the actual excluded input `&#no` and separately expects `["no"]` for the literal `&amp;#no`. Production tag parsing is unchanged. This focused fix is ready for the parent's next CI batch; no local Swift rerun is available. Xcode/app/extension and simulator evidence is still pending.

This is the source checkpoint requested for the parent's first macOS CI run. It is not an iPhone parity or release acceptance claim. The iPhone owner has stopped editing after this report. The parent owns committing/pushing `codex/apple-port`, running Swift/Xcode CI, reviewing simulator screenshots, and returning failures to this owner.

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

Executed Python checks against the effective files:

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
| Pairing/transport | No Bonjour/mDNS route discovery or persistence of route-directory changes returned by hello. P2P is an explicit settings action rather than automatic selection. Device revoke UI is absent: local forget exists. SSH host-key change/error recovery and reconnect after address changes need live checks. | iPhone owner after compile; coordinator supplies transport/device fixtures and current signed Linux release. |
| Sessions/projects | Can choose an existing project and cwd, but cannot create/register a new native project or create its directory. Directory pinning is local. Live legacy history fallback has no older-page UI. Runtime availability/ensure and cold-history takeover require broker acceptance checks. | iPhone owner; live Windows/macOS/Linux session scenarios. |
| Subagents | Uses directory parent metadata only; no full collaboration-event child reconstruction. Opening a child replaces the main selection rather than preserving a dedicated read-only reader with parent anchor. | iPhone owner; child-reader navigation and permission tests. |
| Streaming/history | No measured-row settling equivalent to Android; no saved scroll anchor/minimap. A persisted snapshot without an event watermark currently relies on later polling instead of fully merging buffered live deltas; this can temporarily replace newer text. History reads need race tests for page overlap, gaps and terminal events before acceptance. | iPhone owner; fake-transport model tests and live streaming capture. |
| Markdown/media | No syntax highlighting, rich table layout, math, inline arbitrary Markdown images, code review comments, or image-expiry renewal. Computer-use icon/glyph coverage is a subset. Media reads need full owner/connection renewal tests. | iPhone owner; fixture and live media acceptance. |
| Composer/policy | Stash tokens are styled literal tokens while editing, not Android's inline bulb/title presentation; caret exclusion inside tokens is incomplete. No native file/skill/plugin reference catalog picker. No conversation permission-preset/configuration editor. Fast/settings selection requires live broker validation. Queue, edit and receipt recovery have no executed tests yet. | iPhone owner; actual payload/typecheck and live action checks. |
| Uncertain edit/send recovery | Submitted mutations are not replayed, but `thread/edit/status` recovery is not implemented. A crash between accepted revert and persisting the reverted editor needs reconciliation. Reconciliation removes a persisted accepted draft but does not consistently clear an already displayed matching composer draft. Attachments need expiry/retry recovery. | iPhone owner; recovery fault tests before release. |
| Assistant setup/overview | Preparation is currently explicit rather than automatic first-open preparation. No full app-consent/recovery inventory, member/group views, delivery routing or task-memory controls. Model effort selectors and default-folder settings are absent. Assistant attachment uploads are absent. | iPhone owner; Android parity scenarios and broker fixtures. |
| Assistant tasks/schedules | Existing schedule editing, write-authorized workspace selection, missed-run policy, schedule run history and task continuation UI are absent. Schedule timezone transitions use Foundation's DST API and need comparison with Android's full zone-rule contract. | iPhone owner; schedule/readback tests. |
| Stash editing | Per-line native editing is usable source but has not been checked for IME, multiline selection, caret movement or attachment placement. Not a full Markdown block editor. No speech-recognizer dictation action, Stash AI organization, note-to-note links, or handoff picker to an arbitrary existing conversation. Card preview still needs attachment-path cleanup. | iPhone owner; simulator/device editor tests and screenshot review. |
| Stash reminders/audio | Notification delivery, foreground timing, permission denial, multiple overdue reminders, DST/time changes and audio interruptions are untested. More than 60 simultaneous reminders require rolling scheduling. Recording interruption/background recovery is absent. | iPhone owner and real iPhone acceptance. |
| Extensions | Widget/control/share targets and App Intent routing are not compiled or launched. Partial share-save failure currently retains partial data but needs an idempotent retry design. Widget refresh after share needs an explicit reload. | iPhone owner after Xcode diagnostics; extension host/device checks. |
| APNs/deep links | APNs registration, token rotation, foreground/background notifications and cold-launch routing need device/account validation. Notification-response arrival before model initialization needs retained routing. No service extension is included. | Parent APNs provider owner + iPhone owner + signed device build. |
| Visual/motion | Token colors and brand source are present, but no actual iOS render has been reviewed. Android's custom glyph catalog, sending flight, source-picture morph, sliding selections, list arrivals and bespoke tutorial scenes are not ported at parity. Keyboard, landscape, large type, VoiceOver and reduced-motion screen behavior remain unverified. | Parent reviews `.xcresult`; iPhone owner fixes concrete findings. |
| Cross-platform/release | No iPhone↔Windows/macOS/Linux flow executed. Staged Linux RC47 is trusted but not current-version parity. Apple signing, APNs entitlement, TestFlight installation, upgrade persistence and App Store review/privacy questionnaire are pending. Privacy manifest declarations require release review of dependencies and actual data handling. | Parent/release owner with Apple tools/account/hardware. |

## Immediate handoff

1. Parent commits the shared checkpoint and runs macOS CI using `CodexPocket`.
2. Return Swift compiler/XcodeGen/extension diagnostics to the iPhone owner. Windows source checks cannot establish API/type correctness; possible SDK, AppIntent, SwiftUI type-checking and SQLite concurrency diagnostics remain open.
3. After compilation succeeds, run the prepared tests and inspect the ten retained UI screenshots, then return concrete failures and the selected parity gaps for continued implementation.

All acceptance rows remain pending until their corresponding evidence exists. The source is intentionally handed off now at the user's requested CI boundary.
