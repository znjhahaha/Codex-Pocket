# Apple parity acceptance

Status: implementation in progress. Baseline `c2dc37a` (2026-12-01).

| Area | Acceptance | Evidence |
|---|---|---|
| Pairing / transport | QR, strict certificate pin, LAN/WSS/P2P/SSH, revoke | Pending |
| Sessions | projects, search/filter, pin/archive/rename, creation, drafts, history, subagents | Pending |
| Conversation | streaming, Markdown/media, diff/comments, edit, queue/steer/stop | Pending |
| Policy | model, effort, Plan/Fast, approvals and questions, stale generation protection | Pending |
| Assistant | conversation, overview, tasks, schedules, files, memory, permissions, outbox | Pending |
| Stash | Markdown, tasks, reminders, tags, attachments/audio, references, implementation | Pending |
| Platform entry | widgets, share, controls, notifications, updates | Pending |
| macOS | same desktop thread, CLI, tray/login, Keychain, install/update recovery | Pending |
| Cross-platform | iPhone↔Windows/macOS/Linux and Android↔macOS | Pending |
| Visual | Pocket tokens/glyphs/motion, keyboard, anchors, reduced motion, large type | Pending |
| Release | macOS signature/notarization, TestFlight, device acceptance, App Store review | Requires Apple environment/account |

## Owners and dependencies

- Coordinator owns integration and evidence, capped at two running subagents.
- Apple CI can compile and run simulators; actual Mac desktop ownership, iPhone gestures/camera/push and signed distribution require accessible hardware and developer credentials.
- No code is published or deployed by this acceptance record.
