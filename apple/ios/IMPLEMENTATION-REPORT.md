# iPhone implementation and evidence

Date: 2026-12-01. Worktree: `C:\Users\82206\.codex\worktrees\apple-port\codex2`, branch `codex/apple-port`.

## Current checkpoint

The native app, both extensions and device/simulator transport built with Xcode 26.2. At `52f224c`, 121 PocketCore, 18 app-model and 18 of 20 UI cases passed on iOS 26.2. Native tabs/dark keyboard, all Stash editor cases, default-folder readback and task continuation passed. Schedule editing opened a new form, and return-to-latest stayed at the saved anchor; their sheet-item/ScrollPosition fixes await CI. Initial glass screenshots were inspected. At `c53d04a`, Mac checks and 122 core tests passed, but the read-only accessibility environment overrides failed app compilation before UI tests. That fixture now controls Dynamic Type and only Pocket custom effects. At `95d370a`, all 136 core tests including 14 permission cases passed; a NavigationLink overload stopped app compilation and was corrected in `098c20b`. iOS 18 compatibility has not run. The earlier `01decb6` baseline passed all 112 core, 17 app and 14 UI cases. See `../ACCEPTANCE.md` for exact runs and remaining gates.

Actual simulator screenshots were inspected by the coordinator. They exposed an accidental zoom-navigation dismissal while reading Markdown, a missing composer placeholder and tutorial contrast defects, all corrected in subsequent commits. Mac browser fixture screenshots and simulator screenshots are separate from signed installed-app and hardware acceptance.

Recovery now has passing core/app evidence for metadata-only desktop history, native watermark provenance, atomic draft reads and acceptance floors, uncertain edit/send reconciliation and exact paired-computer APNs routing. Device-only Keychain, real network changes, notifications and live broker journeys still need acceptance.

The automatic public-route P2P policy keeps in-flight requests on their original route until receipts return. Rust/native P2P, Mac and Swift policy/activity tests passed. Durable attachment identities, accepted-receipt tombstones, atomic draft migration and scoped import persistence now have seven passing core and three passing app-model cases at `1bd029c`. Actual device route transitions and remote attachment expiry remain unverified.

The current source uses native Liquid Glass navigation and floating controls on iOS 26, with regular-material/opaque accessibility fallbacks on iOS 18. CI now selects Xcode 26.2 and the iOS 26.2 runtime, followed by a focused same-binary iOS 18.5 check. `LIQUID-GLASS.md` records the exact surfaces and pending render checks. Saved anchors restore correctly; the return-to-latest correction uses a single native ScrollPosition and awaits simulator verification.

Stash dictation, interrupted audio retention, share retry deduplication and bounded reminder batches are implemented. Nine capture recovery cases passed before `f1864c9`; all seven new core cases passed in that run, while the three editor UI cases exposed the failures above. Reminder delivery beyond queued batches while the app stays suspended is still an Android-parity gap. Shortcut metadata training emitted diagnostics even though the extensions built; actual Shortcut/Control Center hosting is not accepted yet.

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

## Implemented source flows

### Connection, identity and storage

`WireConnection.swift` creates a generated `PocketClient` per connection generation. Blocking connect/request/event/disconnect/SSH/P2P calls run in detached tasks. Requests and event polling can execute independently. Identity is checked after `hello`; late replies are rejected when the connection generation changes.

QR camera capture and pasted JSON pairing validate version, expiry, room, phone token and certificate pin shape before Rust performs route/pin validation. `pair` sends the Android fields `pairingToken`, `deviceId`, `deviceName`; paired connection configuration and returned device credentials are stored in device-only Keychain. Multiple paired computers can be selected or forgotten.

SSH supports password and PEM/private-key passphrase, an unauthenticated host-fingerprint probe, explicit fingerprint confirmation, host inspection, signed-bundle preparation and pairing. The saved `ssh.backendPort` is derived from the returned `kind: lan`, `tls://...:<port>` route, including reuse of an installed host on a different port. The SSH target stays inside the Keychain connection record.

Settings exposes direct connection and its automatic-selection preference. Eligible relay/Cloudflare routes negotiate a candidate, validate hello/sync, then retire the old route only after outstanding requests finish. A failed candidate leaves the original route in use. Native handoff tests passed; linked iPhone migration and real network-transition acceptance remain open.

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
- Native searchable file/skill/plugin catalog with folder browsing. Only selected, intact UTF-16 draft spans produce native skill/mention inputs; plain typed or pasted text carries no catalog identity. Text, spans and revision persist atomically. Sending re-reads the catalog and fences runtime/workspace/connection changes; unknown writes remain blocked.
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
- Schedule creation supports Once/Daily/Weekly/Interval, exact external workspace permission proof and explicit write confirmation. Existing schedules can edit their prompt/recurrence/missed policy while retaining directory and write authority; unchanged intervals retain their anchor. Schedule history, task follow-ups, task memory and advertised task/coordinator model-effort controls are implemented; see `ASSISTANT-CHECKPOINT.md` for their evidence.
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
- Pocket light/dark palette, native typography/Dynamic Type, section/card controls, brand drawing, assistant face, quiet progress, native sheets and push navigation. Reduced motion/low-power/high-contrast checks cover custom animated controls; broader motion parity is still incomplete.
- Tutorial, appearance settings and an opaque App Store-sized icon.

## Tests prepared for CI

PocketCore tests cover pairing rejection, composite identities, duplicate/gapped events, summary-only reasoning, send/steer/queue payloads, explicit Plan/Fast defaults, media offsets/identity, interrupted journal recovery, same-scope uncertainty, preserving a newer draft, attachment traversal, fenced task parsing, task-only completion, reference handoff, tags, assistant receipt admission, APNs capability/environment gating, SSH reused backend port, retained-handoff eligibility and timezone/DST serialization.

App unit tests cover APNs build configuration, composer admission without ownership, absence of an on-phone runtime and staged signed Linux bundle hierarchy. The last test intentionally fails when staging is omitted.

UI tests capture first run, pairing, conversation, code, approval, Stash inbox, Stash editor, assistant, assistant overview and settings. Each attachment uses `.keepAlways`. Fixtures exist only inside `#if DEBUG` and only after `--ui-fixture`; fixtures use a temporary database and do not connect or touch Keychain. The fixture Stash test performs capture and opens the saved note. Other fixture tests establish navigation/render checkpoints, not remote behavior.

The coordinator inspected retained simulator screenshots, including the initial iOS 26 glass controls. The child menu round trip and all Stash editor cases passed. Expanded native Form/List/glass-button and accessibility renders await inspection; fixture rendering does not establish remote behavior.

## Remaining gaps against the acceptance matrix

| Acceptance area | Remaining functionality / quality gap | Next owner and evidence needed |
|---|---|---|
| Pairing/transport | No Bonjour/mDNS route discovery. Automatic P2P selection is implemented but awaits linked iPhone tests. New route persistence and revoke UI need live broker/Keychain checks. SSH host-key change/error recovery and reconnect after address changes need live checks. | iPhone owner after compile; coordinator supplies transport/device fixtures and current signed Linux release. |
| Sessions/projects | Directory creation, project registration/reuse, association materialization and exact readback are implemented; six core tests passed at `9832faa`. Directory pinning remains local. Runtime availability/ensure and cold-history takeover require broker acceptance checks. | Parent runs UI/live Windows/macOS/Linux session scenarios. |
| Subagents | Collaboration records now reconstruct scoped children; a dedicated reader owns child history/media without replacing the parent selection, draft or approvals. Core roster tests passed; the parent-draft UI regression is blocked at the menu in the last completed run, the UIKit menu correction passed at `f1864c9`. Live child ownership/history remains unverified. | Parent runs core/UI tests and live child-reader acceptance. |
| Streaming/history | Saved row/follow-latest restoration is implemented and awaits UI CI. No measured-row settling equivalent to Android or minimap. Core merge, overlap and terminal-event tests passed; app-model event-boundary tests passed. Live broker gaps, runtime changes and remote rollback need acceptance checks. | Parent runs reading UI and live streaming acceptance. |
| Markdown/media | Native headings, lists, quotes, tables, fenced code highlighting and standalone HTTP(S) Markdown images are implemented; seven parser tests passed. Math, embedded inline images, code review comments and image-expiry renewal remain open. Media reads need owner/connection renewal tests. | Parent owns renderer/icon changes and screenshot checks; live media acceptance remains open. |
| Composer/policy | Stash tokens are styled literal tokens while editing, not Android's inline bulb/title presentation; caret exclusion inside tokens is incomplete. Native file/skill/plugin catalogs, folder browsing and UTF-16 verified draft spans are implemented; selected identities are revalidated against the current workspace/catalog before sending. Core/app/UI cases await CI. The native permission-preset form is integrated with advertised choices, exact revision/identity checks, full-access confirmation and durable unknown-write blocking; its core/app/UI tests await CI. Fast/settings selection requires live broker validation. Core edit/receipt and app-model draft tests passed; live queue/edit acceptance remains open. | iPhone owner; actual payload/typecheck and live action checks. |
| Uncertain edit/send recovery | Core recovery/SQLite and app-model draft/attachment cleanup tests passed, including crash after accepted receipt and imports during restoration. Expired edit credentials retain the draft. Real interrupted writes and attachment expiry remain pending. | Parent runs live recovery acceptance. |
| Assistant setup/overview | Safe automatic first-open preparation, model/effort controls, task memory and default-folder readback are implemented. Full app-consent/recovery inventory, member/group views, delivery routing and Assistant attachment uploads remain absent. | iPhone owner; CI and live broker journeys. |
| Assistant tasks/schedules | Existing schedule editing, authorized external workspace selection, missed policy, run history and durable task continuation are implemented. Old one-shot dates and host-authored zone rules are preserved by iOS and the broker; 22 Rust schedule cases passed, including both missed policies without replay. | Parent runs Swift/UI and live readback checks. |
| Stash editing | Native caret-based dictation, text/attachment blocks and virtual fields around attachment-only notes are implemented. Previews hide attachment paths. IME, multiline selection and attachment placement need inspection. AI organization, note-to-note links and arbitrary-conversation handoff remain absent. | Parent/owner run simulator/device editor checks. |
| Stash reminders/audio | Interrupted recordings are retained until saved. Reminders use bounded batches and replenish while active/on return; notifications beyond the queued batch are not guaranteed while suspended. Notification delivery, permission denial, overdue batches, DST/time changes and audio interruptions require device checks. | Parent and real iPhone acceptance. |
| Extensions | Share retries keep one note and reuse accepted assets within the current extension invocation; successful writes reload widgets. Widget/control/share hosting, App Intent routing and actual extension execution remain unverified. | Parent runs Xcode and extension/device scenarios. |
| APNs/deep links | Renewal and cold-launch buffering are implemented; APNs registration, rotation, foreground/background delivery and routing need device/account validation. Renewal needs a foreground connection before expiry. No service extension is included. | Parent APNs provider owner + iPhone owner + signed device build. |
| Visual/motion | User selected Apple-native controls over Android-specific control styling/motion. Native glass buttons/tabs/toolbars, floating composers, Form/Section, List/Picker, GroupBox and page controls are in source. iOS 26/18 final render checks, landscape, large type, VoiceOver and reduced-motion/transparency behavior remain unverified. | Parent reviews `.xcresult` screenshots and navigation/keyboard tests. |
| Cross-platform/release | No iPhone↔Windows/macOS/Linux flow executed. Staged Linux RC47 is trusted but not current-version parity. Apple signing, APNs entitlement, TestFlight installation, upgrade persistence and App Store review/privacy questionnaire are pending. Privacy manifest declarations require release review of dependencies and actual data handling. | Parent/release owner with Apple tools/account/hardware. |

## Next integration

The coordinator is validating schedule-sheet identity, native scroll-position behavior, the new permission form and expanded native control renders. The permission owner verified broker payload contracts and supplied focused core/app/UI cases; 14 core cases passed. The coordinator completed native file/skill/plugin catalogs and draft spans after the owner hit request-rate limits; the independent reviewer is checking this candidate. Keep the remaining matrix items open until their implementation and acceptance evidence exist. Hosted CI is the Swift/Xcode execution path; this Windows machine has neither Xcode nor Apple hardware.
