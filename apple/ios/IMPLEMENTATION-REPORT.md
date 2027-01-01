# iPhone implementation and evidence

Updated January 1, 2027 (1.0.8–1.0.10 port, branch `codex/next`). Earlier checkpoints below are from December 3, 2026, worktree `C:\Users\82206\.codex\worktrees\apple-port\codex2`, branch `codex/apple-port`.

## Port of 1.0.8–1.0.10 features (unverified locally)

The following Android features were ported to iOS on `codex/next`. No Swift toolchain is installed on this computer, so none of it has been compiled or run here: only bracket/quote balance and `git diff --check` were checked locally. Compilation and tests await macOS CI (`scripts/apple/test-ios.sh`: `swiftc -frontend -parse`, `swift test --path apple/Packages/PocketCore`, XcodeGen, simulator tests).

- Full-text search across conversations: `PocketCore/ContentSearch.swift` (`ContentSearch`, `ContentMatch`, `ContentHit`, `contentHit`, `contentMatches(reply:computerID:)`, `mergeContentMatches(shown:next:)`), `PocketCore/ConversationJump.swift` (`ConversationJump.find(in:)`), `App/ContentSearchModel.swift` (`ContentSearchSource`, `ContentSearchModel`, `ConversationJumpStore`), `UI/HomeContentMatches.swift` (content-match rows on the home page), `UI/SessionsView.swift` (wiring, open a hit at its message). Tests: `PocketCoreTests/ContentSearchTests.swift`, `ios/Tests/ContentSearchModelTests.swift`.
- Find inside a conversation: `PocketCore/ConversationFind.swift` (`ConversationFinds`, `FindRow`, `FindMatch`, `FindResult`, `FindOlder`), `UI/ConversationFindBar.swift` (`ConversationFindBar`, `ConversationFindState`, `TranscriptMark`), `UI/ConversationView.swift` ("在对话中查找" in the menu; the bar sits under the header; matches are tinted with `transcriptMark`; older pages can be read from the bar). Tests: `PocketCoreTests/ConversationFindTests.swift`, `ios/Tests/ConversationFindTests.swift`.
- Search jump into a conversation: `ConversationView` consumes `ConversationJumpStore.pending` once the transcript has settled, reads older pages when needed, scrolls to the row, tints it, and shows "没有找到这条消息" when it cannot be found.
- "回来看一眼" (recap): `PocketCore/ConversationRecap.swift` (`ConversationRecaps`, `RecapRecord`, `RecapSpan`, `RecapSummary`, `recapAway`, `recapLines`), `App/ConversationRecapController.swift`, `UI/ConversationRecapCard.swift` (`ConversationRecapCard`, `ConversationRecapLayer`), `UI/ConversationView.swift` (open on appear/foreground, update on timeline or caught-up changes, 15 s beat, leave on background/disappear, read-through dismiss when the end is reached after the first unseen row, "从这里看起" goes to `ConversationRecaps.row(rows:summary:)`). `PocketModel.forget` removes a computer's recap records (`ConversationRecapController.removeRecords`). Tests: `PocketCoreTests/ConversationRecapTests.swift`, `ios/Tests/ConversationRecapControllerTests.swift`.
- Not ported from the same Android line: "界面变化 · N" page timeline (`PageTimeline`), the push-presence "visible conversation" notice (`push/presence` with `threadId` on selection change and every 15 s; iOS still reports it on push registration and on going to background only).

## Current checkpoint

The December 3 revision follows the user's Android appearance requirement: shared Pocket colors, MiSans fonts, icons, controls and page layout, while preserving native input and platform integrations. Candidate `5950c2b` passed core155/app39 and four of five iOS 18 chrome cases. All ten screenshots were inspected: home tabs, Stash input with keyboard, model/note choices and accessible tutorial are usable. Native back still failed; the full iOS 26 run also exposed app exits during nested navigation. Current candidate `e87d5b4` removes arbitrary forwarding to UIKit's private delegate while retaining the original native gesture and transition. Its native-back case passed in `47080707998`, with before/after screenshots inspected. Full same-artifact testing in `47082797320` passed 74 cases on iOS 26 (39 app + 35 UI) and 54 on iOS 18 (39 app + 15 UI), with no failures or skips. All 71 screenshots were inspected. Exact-source device build `47082804802` produced the verified unsigned 1.0.1/build 11 IPA. The earlier `f80258c` full run stopped responding and produced no complete result.

The earlier candidate `c43dba0` passed 155 PocketCore tests, 35 app and 32 UI cases on iOS 26, and 35 app and 14 UI cases on iOS 18 in run `46899962910`. It includes the reading-position, permission, model-picker and note-link corrections. See `../ACCEPTANCE.md` for the candidate history; these results do not accept the later visual changes.

Actual simulator screenshots were inspected by the coordinator. They exposed an accidental zoom-navigation dismissal while reading Markdown, a missing composer placeholder and tutorial contrast defects, all corrected in subsequent commits. Mac browser fixture screenshots and simulator screenshots are separate from signed installed-app and hardware acceptance.

Recovery now has passing core/app evidence for metadata-only desktop history, native watermark provenance, atomic draft reads and acceptance floors, uncertain edit/send reconciliation and exact paired-computer APNs routing. Device-only Keychain, real network changes, notifications and live broker journeys still need acceptance.

The automatic public-route P2P policy keeps in-flight requests on their original route until receipts return. Rust/native P2P, Mac and Swift policy/activity tests passed. Durable attachment identities, accepted-receipt tombstones, atomic draft migration and scoped import persistence now have seven passing core and three passing app-model cases at `1bd029c`. Actual device route transitions and remote attachment expiry remain unverified.

The current source uses Pocket headers, home dock, grouped rows and floating controls on both iOS 26 and iOS 18, with opaque accessibility fallbacks. CI selects Xcode 26.2 and the iOS 26.2 runtime, followed by a focused same-binary iOS 18.5 check. `LIQUID-GLASS.md` records the surfaces and accepted simulator renders. Saved-anchor restoration and return-to-latest passed in the earlier candidate and are included in the current UI checks.

Stash dictation, interrupted audio retention, share retry deduplication and bounded reminder batches are implemented. Capture recovery and the earlier editor cases passed. Reminder delivery beyond queued batches while the app stays suspended is still an Android-parity gap. Shortcut metadata training emitted diagnostics even though the extensions built; actual Shortcut/Control Center hosting is not accepted yet.

## Integration entry points

- XcodeGen specification: `apple/project.yml`; project `CodexPocket.xcodeproj`; scheme `CodexPocket`.
- iOS 18+, SwiftUI/UIKit, Swift language mode 5 with targeted concurrency checking. Native iPhone app only; no on-phone Codex executor.
- Targets: `CodexPocket`, `PocketWidgets` (home-screen widget and iOS 18 Control Center control), `PocketShare`, `PocketAppTests`, `PocketUITests`.
- Local packages: `Packages/PocketCore` product `PocketCore`, and coordinator-owned `Transport` product/module `PocketWire`. The app imports the generated wrapper, rather than linking the XCFramework without its Swift layer.
- App bundle `dev.codexpocket.ios`; extensions `.widgets` and `.share`; App Group `group.dev.codexpocket.ios`. Team is `$(POCKET_DEVELOPMENT_TEAM)`.
- Debug APNs payload environment `sandbox`, entitlement `development`; Release payload/entitlement `production`. The Info.plist key is `PocketAPNsEnvironment`.
- The generated `ios/Resources/LinuxRuntimes` resource is a folder reference, preserving `<architecture>/...`. SSH defaults to `Bundle.main.url(forResource: architecture, withExtension: nil, subdirectory: "LinuxRuntimes")`. Files import is an optional override. Rust verifies the bundle before remote preparation.
- The device IPA from run `47046705831` embeds signed Linux 1.0.1 bundles for both supported architectures. Its package verifier checks the manifests, signatures and executable contents after unpacking the finished IPA. The older checked-in fixture is not the device package input.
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
- Pocket light/dark palette, Android MiSans typography with Dynamic Type, section/card controls, brand drawing, assistant face, quiet progress, native sheets and push navigation. Reduced motion/low-power/high-contrast checks cover custom animated controls; broader motion parity is still incomplete.
- Tutorial, appearance settings and an opaque App Store-sized icon.

## Tests prepared for CI

PocketCore tests cover pairing rejection, composite identities, duplicate/gapped events, summary-only reasoning, send/steer/queue payloads, explicit Plan/Fast defaults, media offsets/identity, interrupted journal recovery, same-scope uncertainty, preserving a newer draft, attachment traversal, fenced task parsing, task-only completion, reference handoff, tags, assistant receipt admission, APNs capability/environment gating, SSH reused backend port, retained-handoff eligibility and timezone/DST serialization.

App unit tests cover APNs build configuration, composer admission without ownership, absence of an on-phone runtime and staged signed Linux bundle hierarchy. The last test intentionally fails when staging is omitted.

UI tests capture first run, pairing, conversation, code, approval, Stash inbox, Stash editor, assistant, assistant overview and settings. Each attachment uses `.keepAlways`. Fixtures exist only inside `#if DEBUG` and only after `--ui-fixture`; fixtures use a temporary database and do not connect or touch Keychain. The fixture Stash test performs capture and opens the saved note. Other fixture tests establish navigation/render checkpoints, not remote behavior.

The coordinator inspected retained simulator screenshots, including the initial iOS 26 glass controls. The child menu round trip and all Stash editor cases passed. The December 3 Pocket-styled page and accessibility renders await inspection; fixture rendering does not establish remote behavior.

## Remaining gaps against the acceptance matrix

| Acceptance area | Remaining functionality / quality gap | Next owner and evidence needed |
|---|---|---|
| Pairing/transport | No Bonjour/mDNS route discovery. Automatic P2P selection is implemented but awaits linked iPhone tests. New route persistence and revoke UI need live broker/Keychain checks. SSH host-key change/error recovery and reconnect after address changes need live checks. | iPhone owner after compile; coordinator supplies transport/device fixtures and current signed Linux release. |
| Sessions/projects | Directory creation, project registration/reuse, association materialization and exact readback are implemented; six core tests passed at `9832faa`. Directory pinning remains local. Runtime availability/ensure and cold-history takeover require broker acceptance checks. | Parent runs UI/live Windows/macOS/Linux session scenarios. |
| Subagents | Collaboration records reconstruct scoped children; a dedicated reader owns child history/media without replacing the parent selection, draft or approvals. Core roster and earlier parent-draft navigation cases passed. Live child ownership/history remains unverified. | Current simulator child-reader checks passed; live host acceptance remains. |
| Streaming/history | Saved row/follow-latest restoration passed earlier simulator cases. No measured-row settling equivalent to Android or minimap. Core merge, overlap and terminal-event tests and app-model event-boundary tests passed. Live broker gaps, runtime changes and remote rollback need acceptance checks. | Current reading UI checks passed; live streaming acceptance remains. |
| Markdown/media | Native headings, lists, quotes, tables, fenced code highlighting and standalone HTTP(S) Markdown images are implemented; seven parser tests passed. Expired image reads now request the same conversation item and image slot from its original history source, then restart the byte read. The regression covers expiry mid-transfer and rejection of a changed gallery. Math, embedded inline images and code review comments remain open. | Parent owns renderer/icon changes and screenshot checks; live media acceptance remains open. |
| Composer/policy | Stash tokens are styled literal tokens while editing, not Android's inline bulb/title presentation; caret exclusion inside tokens is incomplete. Native file/skill/plugin catalogs, folder browsing and UTF-16 verified draft spans are implemented; selected identities are revalidated against the current workspace/catalog before sending. Core/app/UI cases passed in the final candidate. The native permission-preset form is integrated with advertised choices, exact revision/identity checks, full-access confirmation and durable unknown-write blocking; its core/app/UI tests passed in the final candidate. Fast/settings selection requires live broker validation. Core edit/receipt and app-model draft tests passed; live queue/edit acceptance remains open. | iPhone owner; actual payload/typecheck and live action checks. |
| Uncertain edit/send recovery | Core recovery/SQLite and app-model draft/attachment cleanup tests passed, including crash after accepted receipt and imports during restoration. Expired edit credentials retain the draft. Real interrupted writes and attachment expiry remain pending. | Parent runs live recovery acceptance. |
| Assistant setup/overview | Safe automatic first-open preparation, model/effort controls, task memory and default-folder readback are implemented. Full app-consent/recovery inventory, member/group views, delivery routing and Assistant attachment uploads remain absent. | Simulator setup/overview checks passed; live broker journeys remain. |
| Assistant tasks/schedules | Existing schedule editing, authorized external workspace selection, missed policy, run history and durable task continuation are implemented. Old one-shot dates and host-authored zone rules are preserved by iOS and the broker; 22 Rust schedule cases passed, including both missed policies without replay. | Swift/UI checks passed; live readback checks remain. |
| Stash editing | Native caret-based dictation, text/attachment blocks and virtual fields around attachment-only notes are implemented. Previews hide attachment paths. IME, multiline selection and attachment placement need inspection. The native editor links notes by title and ID. Core and simulator cases exercise completion, navigation and returning to the source note. AI organization and arbitrary-conversation handoff remain open. | Simulator editor checks passed; device IME and attachment checks remain. |
| Stash reminders/audio | Interrupted recordings are retained until saved. Reminders use bounded batches and replenish while active/on return; notifications beyond the queued batch are not guaranteed while suspended. Notification delivery, permission denial, overdue batches, DST/time changes and audio interruptions require device checks. | Parent and real iPhone acceptance. |
| Extensions | Share retries keep one note and reuse accepted assets within the current extension invocation; successful writes reload widgets. Widget/control/share hosting, App Intent routing and actual extension execution remain unverified. | Parent runs Xcode and extension/device scenarios. |
| APNs/deep links | Renewal and cold-launch buffering are implemented; APNs registration, rotation, foreground/background delivery and routing need device/account validation. Renewal needs a foreground connection before expiry. No service extension is included. | Parent APNs provider owner + iPhone owner + signed device build. |
| Visual/motion | User requires Android appearance while retaining native platform capabilities. Shared Pocket fonts, colors, icons, controls, headers and home dock replace system control styling. UIKit backdrop blur approximates Android diffusion; its lens refraction remains a visual difference. iOS 26/18 render checks and the large-text/reduced-custom-effects fixture passed. Landscape, device VoiceOver and system reduced-motion/transparency still need hardware acceptance. | Simulator screenshots and navigation/keyboard tests accepted; device accessibility checks remain. |
| Cross-platform/release | No iPhone↔Windows/macOS/Linux device flow executed. The unsigned IPA embeds verified signed Linux 1.0.1 resources. Self-signing requires profiles that retain the shared App Group; installation, upgrade persistence and device journeys remain unverified. APNs also requires the tester's configured topic/provider. Store distribution is outside the selected preview. | Release owner publishes the accepted preview; tester performs signing and device journeys with their team and phone. |

## Current integration

The December 3 delivery keeps the published Android/Windows 1.0.1 assets unchanged. The Apple preview uses the current Pocket-styled iPhone candidate and independently verified Mac package provenance. The accepted preview.2 iPhone source is `e87d5b4` with successful iOS 26/18 simulator acceptance and verified device IPA build 11. Mac reuses source `a25bbe5`; its package provenance and hardware limitations remain separate.
