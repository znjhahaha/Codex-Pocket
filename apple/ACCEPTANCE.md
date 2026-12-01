# Apple parity acceptance

Status: implementation in progress. Baseline `c2dc37a` (2026-12-01). Latest pushed checkpoint: `355b749`; this is not a release candidate or a full parity claim.

| Area | Acceptance | Evidence |
|---|---|---|
| Pairing / transport | QR, strict certificate pin, LAN/WSS/P2P/SSH, revoke | Mac native wire tests and actual P2P handoff passed on `66254cf`; device/simulator XCFramework built. SSH lifecycle shell fixtures passed. Device/real-host journeys pending. |
| Sessions | projects, search/filter, pin/archive/rename, creation, drafts, history, subagents | Pending |
| Conversation | streaming, Markdown/media, diff/comments, edit, queue/steer/stop | Pending |
| Policy | model, effort, Plan/Fast, approvals and questions, stale generation protection | Pending |
| Assistant | conversation, overview, tasks, schedules, files, memory, permissions, outbox | Pending |
| Stash | Markdown, tasks, reminders, tags, attachments/audio, references, implementation | Pending |
| Platform entry | widgets, share, controls, notifications, updates | Pending |
| macOS | same desktop thread, CLI, tray/login, Keychain, install/update recovery | `355b749` passed Mac backend/desktop type-check and targeted native tests; frontend suite stopped because Chromium was not installed. The CI script now installs its locked browser before testing. Official DMG layout observed; signature inspection exposed an inline-requirement argument bug now corrected. Live desktop ownership/update acceptance pending. |
| Cross-platform | iPhone↔Windows/macOS/Linux and Android↔macOS | Pending |
| Visual | Pocket tokens/glyphs/motion, keyboard, anchors, reduced motion, large type | Pending |
| Release | macOS signature/notarization, TestFlight, device acceptance, App Store review | Requires Apple environment/account |

## Owners and dependencies

- Coordinator owns integration and evidence, capped at two running subagents.
- Apple CI can compile and run simulators; actual Mac desktop ownership, iPhone gestures/camera/push and signed distribution require accessible hardware and developer credentials.
- Source checkpoints are pushed to the authorized `codex/apple-port` branch. Main has not been merged; no Apple installation package or release has been published.
- Windows and Android CI both passed for `355b749` (run `46631422767`). Earlier unchanged Android timing failures are recorded in the implementation log; this passing run is the compatibility evidence for this checkpoint.
- All 52 Swift core tests passed on Mac at `355b749`, including recovery and Markdown. App compilation exposed one missing SwiftUI closing brace; that is fixed for the next run. The new project-creation tests require their own Swift/Xcode evidence; no simulator screenshot has yet been accepted.
