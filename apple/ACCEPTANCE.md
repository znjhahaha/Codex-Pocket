# Apple parity acceptance

Implementation remains in progress against baseline `c2dc37a` (2026-12-01). Work is on `codex/apple-port`; main is not merged and no Apple release has been published. A successful build or fixture screenshot does not establish full functional parity.

## Verified checkpoints

| Candidate / CI run | Observed result |
|---|---|
| `9832faa` / `46633877390` | Official Mac artifact signature and Gatekeeper passed: `ChatGPT.app`, `com.openai.codex`, version `26.1120.50957`, build `30866`, Team `2DC432GLL2`. Layout/publisher evidence is in `macos/CODEX-DESKTOP-EVIDENCE.json`. |
| `40fece0` / `46638426913` | Mac job passed: native wire/P2P, backend checks, 310 frontend tests, browser login/update flow, 168 runtime tests (one existing ignored), native login helper compilation and packaging tests. iPhone core/app tests passed; UI runner initialization failed before UI cases. |
| `e4a0b82` / `46642083931` | Native device/simulator transport, app and extensions built. 79 core and 11 app-model tests passed. Eight of nine UI cases passed; child-reader navigation failed at the toolbar menu while the keyboard was open. Markdown scroll, Stash capture, tutorial, pairing, approval and assistant overview cases passed. |
| `e4a0b82` / `46642084267` | Live official Mac app passed trust/isolation checks, then exited before creating the isolated socket. Same-conversation support remains unverified; this result does not identify the exit cause. |
| `f1864c9` / `46642603917` | Mac job passed. 86 core and 11 app-model tests passed. All nine original UI cases passed, including child navigation/draft retention. Three new Stash cases failed: two toolbar-menu accessibility failures and one paragraph test whose cursor setup left the caret at the beginning. Native Stash menu and explicit cursor-position setup are prepared for the next run. |
| `3777e75` / `46644301098`, `46644301277` | Windows/Android checks and the Apple Mac job passed. The pending iPhone job was superseded by the next push; the overall Apple run was cancelled, not passed. New Swift route migration policy/activity tests await iPhone execution. |
| `b14f270` / `46646222632` | Improved live Mac startup probe dispatched with private bounded diagnostics and the source-observed profile override. The isolated app again exited before its socket: natural exit code 21, 443 stderr bytes and no recognized marker. Foundation home/support/temp checks were false; GUI and isolation/trust checks passed. The Mac owner is diagnosing that precise startup boundary. |

Retained local evidence is under `.local/apple-ci/`. Actual simulator screenshots from `7a4db06` were inspected, including conversation, code, approval, Stash, assistant, settings and tutorial. They led to fixes for accidental navigation dismissal, missing composer placeholder and tutorial contrast. Mac browser screenshots cover the management UI fixture; they are not installed native-app screenshots.

## Remaining acceptance by feature

| Area | Implemented and exercised | Remaining work / evidence |
|---|---|---|
| Pairing and transport | QR/code pairing, pinned TLS over LAN/WSS/SSH, native P2P fixture, device revocation and route persistence; 8 Rust unit and 9 wire tests, plus real P2P handoff | Automatic public-to-P2P switching and request retirement need linked Apple tests and real network transitions. Bonjour discovery, live SSH recovery and physical camera/Keychain journeys remain open. |
| Sessions and projects | Search/filter, local pins, archive/rename, project reuse/registration/directory creation, exact readback; six project core tests passed | Runtime takeover and project/session lifecycle against real Windows/macOS/Linux hosts; child-reader UI and parent-draft retention passed at `f1864c9`. |
| History and recovery | Native/persisted source selection, overlap/watermark merges, scoped cursor handling, durable drafts, unknown-write journal and interrupted edit reconciliation; core and app-model tests passed | Saved scroll anchor/minimap, initial row settling, real stream gaps/rollback, media expiry. New attachment identity/receipt cleanup has been prepared for CI. |
| Conversation content and actions | Native Markdown tables/fences/highlighting, diffs, media, approvals/questions, inline edit, queue/steer/stop; simulator Markdown and approval cases passed | Math, inline images, review comments, remote media renewal, live approvals/edit/queue flows, attachment expiry handling. |
| Composer and policy | Advertised model/effort, explicit Plan/Fast, Stash references, text/image input | Native file/skill/plugin catalogs, permission preset editor, full inline reference presentation/caret handling, live setting readback. |
| Assistant | Conversation/outbox, history, overview, tasks, schedules, artifacts, memory and settings; overview UI and draft recovery tests passed | Current task/schedule expansion needs its own CI result. Full consent/recovery inventory, member/group and delivery routing, default-folder remote contract, attachments and live assistant journeys remain open. |
| Stash | Markdown tasks/tags, undo, references, images/documents/audio, dictation, reminders and durable capture; nine capture recovery tests passed | New Enter/caret UI cases exposed the menu and cursor-setup failures above; IME/multiline/attachment placement, AI organization, note links and arbitrary-conversation handoff remain open. |
| Reminders and system entry | Bounded local notification batches, completion/snooze actions, widget/control/shortcut/share source, compiled extensions, share retry recovery | Suspended delivery beyond queued reminder batches, actual extension hosting, shortcut metadata diagnostics, permissions, audio interruptions and device notification actions. |
| macOS | Apple Silicon backend/runtime/UI checks, login helper, native discovery/trust adapters, Keychain and packaging paths | Same official desktop thread is unverified. Current ASAR has internal MessagePort routes; no supported replacement external follower inventory contract is established. Installed login/tray/update/rollback and signed package acceptance remain open. |
| Visual and accessibility | Pocket palette and 93 original vector icons, assistant face, tutorial scenes, native controls, inspected simulator renders | Send flight, source morph, animated selections/list arrivals, large type, landscape, VoiceOver and reduced-motion screen acceptance. |
| Cross-platform | Contract and isolated native transport tests | Actual iPhone-to-Windows/macOS/Linux and Android-to-macOS journeys have not run. |
| Release | Build/archive scripts and signed Linux resource validation | Current staged Linux bundle is trusted RC47, not current-version parity. Matching signed bundles, Apple account/signing, APNs provider deployment/delivery, notarization, TestFlight, upgrade persistence, privacy review and App Store acceptance are pending. |

## Owners and continuation

The coordinator owns integration, final evidence and remote CI, with at most two active subagents. The current iPhone owner handles assistant task/schedule parity; the coordinator integrated an independent attachment-recovery finding about imports during unfinished restoration. The Mac owner is diagnosing exit code 21 and the observed native path selection.

Next: consume the actual iPhone and Mac probe results, fix specific failures, integrate assistant and attachment changes, and rerun their affected checks. The user has authorized pushing this branch for CI. Real hardware and Apple credentials are required for the listed device and distribution gates; hosted simulator tests cannot satisfy those gates.
