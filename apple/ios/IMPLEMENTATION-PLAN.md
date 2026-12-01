# Native iPhone implementation

Accepted design and ownership: `../IMPLEMENTATION.md`. SwiftUI/UIKit on iOS 18+, remote Windows/macOS/Linux SSH execution only. No commits in the shared worktree.

1. PocketCore: preserve wire JSON, composite identities, event ordering, explicit mutation outcomes, SQLite transactions, Stash Markdown and payload construction. Add behavioral tests for gaps, uncertain delivery, task edits, pairing and media validation.
2. iPhone connection owner: Keychain pairing, off-main PocketWire calls, foreground reconnection, authoritative history/access reads, scoped drafts and outbox, APNs registration.
3. Native screens: Pocket tokens, sessions/projects/history/subagents, streaming content, composition controls, approvals, questions, inline editing, assistant workspace, Stash.
4. System integration: App Group storage, share capture, widgets and Control Center, reminders, audio, deep links, tutorial and accessible motion.
5. XcodeGen app/extensions/tests, source checks and exact handoff report. Apple compilation, simulator render/interaction checks, signing, APNs and real-host validation remain cloud/device acceptance gates until run.
