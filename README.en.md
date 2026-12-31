<div align="center">
  <img src="docs/images/v071-app-icon.png" width="88" alt="Codex Pocket" />
  <h1>Codex Pocket</h1>
  <p><strong>The Codex tasks on your computer, in your pocket.</strong><br />Note an idea on your Android phone and hand it to Codex, follow the work as it happens, review diffs, approve commands, and change the model or the direction. From the next version, Claude Code and other coding agents come along too, and several of them can work as a team in one conversation. Your code and your model credentials stay on your own devices.</p>
  <p>
    <a href="README.md">简体中文</a> ·
    <a href="https://codex-pocket.pages.dev">Website</a> ·
    <a href="https://github.com/znjhahaha/Codex-Pocket/releases/latest">Download</a> ·
    <a href="#features">Features</a> ·
    <a href="#coming-in-the-next-version">Next version</a> ·
    <a href="#added-in-recent-versions">Recently added</a> ·
    <a href="#connect-in-three-steps">Connect</a> ·
    <a href="#where-codex-runs">Where Codex runs</a> ·
    <a href="#architecture">Architecture</a> ·
    <a href="#faq">FAQ</a>
  </p>
  <p>
    <a href="https://github.com/znjhahaha/Codex-Pocket/releases/latest"><img src="https://img.shields.io/github/v/release/znjhahaha/Codex-Pocket?label=latest%20release" alt="Latest release" /></a>
    <a href="LICENSE"><img src="https://img.shields.io/github/license/znjhahaha/Codex-Pocket" alt="MIT License" /></a>
    <img src="https://img.shields.io/badge/Android-9%2B-3DDC84" alt="Android 9 and later" />
    <img src="https://img.shields.io/badge/Windows-0078D4" alt="Windows" />
  </p>
  <p><sub>A personal, community open-source project (MIT License). It is not affiliated with OpenAI. When you use it with a computer, that computer has to stay on and online.</sub></p>
</div>

<p align="center">
  <img src="docs/images/v071-hero.png" width="100%" alt="Codex Pocket: the Codex tasks on your computer, in your pocket" />
</p>

> This page is a translation of [README.md](README.md), which is the reference version. The app itself can be used in Simplified Chinese or English (Settings › App settings › Language). The screenshots below show the Chinese interface.

---

## Why Codex Pocket?

When Codex is refactoring, debugging or running a long multi-agent task on your computer, leaving your desk means waiting. Codex Pocket connects an Android phone to that work through a local Rust bridge and an end-to-end encrypted link:

- **The same native conversation, not a copy.** By default Pocket follows Codex Desktop and reads and writes its native conversations, so the phone and the computer see the same context. You can also choose a standalone CLI; an idle conversation is handed back to the desktop safely.
- **Note an idea, hand it to Codex.** In Ideas, one line is enough: no title needed, and it works offline. To-dos, tags, home-screen widgets and other apps' Share menu all save notes. Choose a note and tap Implement, and Pocket opens a new conversation that carries it; the result is written back to the note.
- **Code and API credentials stay on your devices.** The phone never receives or stores model keys. Commands and file changes run on your computer or your own host. Over a public relay, only end-to-end TLS-encrypted bytes are forwarded.
- **Not only a Windows computer.** Besides Windows (Codex Desktop or a standalone CLI), Pocket can connect to a **Linux server over SSH** (it deploys a signed, verified static runtime) and can run Codex **on the Android phone itself**.
- **Not only Codex (next version).** Claude Code, Gemini CLI, OpenCode and other coding agents that speak ACP can be started, approved and switched between modes from the phone. Several agents can also form a team in one conversation: you address members with `@`, they work in parallel, and the lead sums up when they are done.
- **Its own mobile interface, without Material.** The Android app is built with Jetpack Compose on its own `ui.kit` and spring-based motion: a conversation opens out of its row, a message flies from the field into the transcript, controls follow the finger, messages are edited in place, and a ten-chapter animated tour introduces the app.

---

## Features

### 1. Conversations by project, and native sub-agents

- Conversations are grouped and filtered by project, with search, pinning, renaming, archiving and saved drafts. `codex://threads/…` links open the conversation directly. A conversation opens out of its row and folds back into it.
- Markdown, tables, inline code, pictures and collapsed command runs stream as they arrive. Commands, edits and test results update live, and the icon of a running tool moves.
- Open the sub-agent panel to see every sub-task's state and a read-only record of what it did ([screenshot](docs/images/v07-subagents.png)).

<table>
  <tr>
    <td width="50%"><img src="docs/images/v071-sessions.png" alt="Conversations filtered by project" /></td>
    <td width="50%"><img src="docs/images/v071-live.png" alt="Commands, edits and tests in real time" /></td>
  </tr>
</table>

### 2. Ideas: write it down, hand it to Codex

- Type one line at the bottom of Ideas and it is saved. No title, no folder, and it works offline. Notes are listed as pinned, today, yesterday, the last 7 days and earlier; typing `#` completes existing tags; a deleted note can be restored for 6 seconds.
- A `- [ ]` line is a to-do. Tick it on the card; ticking the last one moves the note to Done. The checklist button in the title bar shows only notes with something left to do.
- Notes can be taken without opening Pocket: home-screen widgets (one for to-dos), a quick-settings tile, other apps' Share menu, and "Save to Ideas" on selected text.
- Tap Implement on a note and choose to work in the project directly or in a new git worktree. Pocket opens a conversation with the note attached as a reference (not pasted), you pick the project and send it, and progress and the result are written back to the note's card. Codex on the computer can also help turn one line into a clear request first.

<table>
  <tr>
    <td width="50%"><img src="docs/images/v071-stash.png" alt="Ideas: one line and it is saved" /></td>
    <td width="50%"><img src="docs/images/v071-implement.png" alt="Handing an idea to Codex" /></td>
  </tr>
</table>

### 3. Review diffs line by line and steer at any time

- Finished changes are summarised per file with added and removed lines, and open inline or full screen. Tap a line number to add a comment to the draft of your next message; you send it when you are ready.
- Without going back to the computer you can continue the conversation, steer the running turn, queue a message, stop the turn, approve commands and answer questions. You can switch the model, drag the reasoning-effort rail, and turn Plan mode and Fast on or off where the runtime supports them.
- A user message that can be located can be edited in place. Rewinding the conversation does **not** undo file changes that were already made.

<table>
  <tr>
    <td width="50%"><img src="docs/images/v071-diff.png" alt="Reviewing changes line by line on the phone" /></td>
    <td width="50%"><img src="docs/images/v071-control.png" alt="Changing the model, effort and direction" /></td>
  </tr>
</table>

### 4. Usage, the pocket assistant, and files

- **Workspace files and usage.** Browse the project directory on the computer and preview Markdown. The usage panel switches between Codex's own usage records and the local CC Switch records (read-only), and shows tokens, cost, time to first token and output speed by date, upstream, model and conversation.
- **The pocket assistant.** Give it a task and it looks through your projects, dispatches working conversations and brings back a conclusion; the reference cards in its reply open the conversations it used. Plans and reminders, working conversations, files, memory and past conversations are gathered in its overview. Its permission is either "ask when needed" or "full access", and its name, tone and model are set in the assistant's settings.

<table>
  <tr>
    <td width="50%"><img src="docs/images/v071-usage.png" alt="Usage, cost and speed over time" /></td>
    <td width="50%"><img src="docs/images/v071-assistant.png" alt="The assistant's conclusion with reference cards" /></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/images/v071-files.png" alt="Project files and Markdown preview" /></td>
    <td width="50%"><img src="docs/images/v071-tour.png" alt="The ten-chapter tour shown on first launch" /></td>
  </tr>
</table>

### 5. End-to-end encryption and connection diagnostics

- Pairing verifies the computer's identity certificate. The route in use, the installed version, the running bridge version and the state of the background supervisor can be inspected on both the phone and the desktop.

<p align="center">
  <img src="docs/images/v071-security.png" width="85%" alt="End-to-end encryption and computer identity check" />
</p>

> The phone screenshots above come from promo video v4: the real light interface recorded on the MuMu emulator with the demo project `pocket-demo`, with the computer's name and local paths blurred. Some screens, such as to-dos in Ideas, the assistant's overview and its permission choice, come from the development branch and ship with the next version.

---

## Coming in the next version

The features below are finished on the development branch and were tried on the MuMu emulator. **They are not in a release yet** (the latest release is 1.0.10) and ship with the next version. The phone and the computer both have to be upgraded to it.

### Other coding agents

- **"Who does the work" when starting a conversation.** Besides Codex, every agent installed on the computer is listed. Pocket knows 23 agents that speak the [Agent Client Protocol](https://agentclientprotocol.com) (ACP), among them Claude Code, Gemini CLI, OpenCode, Qwen Code, GitHub Copilot, Cursor Agent, Goose, Kiro, Kimi, Cline and Factory Droid. Those that are not installed are folded away with the reason. You can add your own in `agents.json` on the computer. For now only the Windows computer side carries the ACP adapter; Linux over SSH and macOS do not support other agents yet.
- **It works like a Codex conversation.** Replies stream in, commands and file changes show as they happen, and approvals and questions come to the phone. Messages can be queued, a running turn steered, a conversation forked or compacted. The agent's own modes (whether it asks before acting) are switched beside the message field, and a mode that never asks is shown in the caution colour. The agent's own slash commands appear in the `/` menu.
- **Each agent has its own mark and motion.** The home list, the conversation header and the menu show which agent a conversation belongs to; while Claude works its mark becomes its spark. The home list can be filtered by agent.
- **Conversations working together.** "Hand to another agent" in the conversation menu passes the current context on to another agent. "Give a task" has another agent do one thing; its progress shows above the message field, and its result can be brought into your draft with one tap. Agents can also give tasks to other conversations through a collaboration tool Pocket provides.
- Only what the agent really supports is shown. Editing a sent message and goals have no equivalent in ACP and are not offered, and Codex's own permissions, extensions and quota do not appear in other agents' conversations.

### Teams: several members in one conversation

- Seat a team in a conversation, for example a frontend, a backend, a reviewer and a tester. Each member is a role played by an agent, with its own model if you like (the frontend on Claude Code · haiku, the backend on Codex). The conversation's own agent is the lead.
- Address a member with `@frontend`. Address several in one message and they start at once. Members can address each other at the start of a line in their answers (up to a set depth), and a reviewer can be asked to look at a member's changes; the verdict and comment cards appear in the conversation.
- **The lead sums up by itself.** When everything you or the lead handed out has ended, the lead takes one more turn and says who did what. If you stop a member partway, the lead takes it from there and does not call the stopped member back on its own.
- **The lead proposes members.** When the lead thinks a tester is needed, it puts a card under its answer ("Tester · Claude Code · haiku: in charge of …"). The member joins only when you tap Add; Edit lets you change it first, and Decline drops it.
- **You can see what each member is doing.** A member's block shows its current step ("Running Terminal", "Editing index.html") and how long it has taken. After 3 minutes with nothing new it turns to a warning that the member may be stuck, with Stop beside it. While a member works, the line on the left opens into two lanes: a signal runs down one, turns at the foot and comes back up the other into the member's mark.
- Rules can be switched at any time: the lead handing out work, members calling each other, the summary when work is done, and the depth of relays. A request a rule held back waits under "Yours to decide" until you decide.
- Every member has its own full conversation, opened from the icon in its block. The Teams page (小组) of the Windows management window (Ctrl+5) shows what members are doing and can stop a member and change parts and rules.

<table>
  <tr>
    <td width="50%"><img src="docs/images/v11-team-working.png" alt="A team member at work: its current step and the two-lane signal line" /></td>
    <td width="50%"><img src="docs/images/v11-team-proposal.png" alt="The lead proposes a member, who joins only when you tap Add" /></td>
  </tr>
</table>

### Bringing in Claude Code's own sessions

- Sessions you started with Claude Code in a terminal can now be brought into Pocket. Filter by agent, by words in the title or folder, by time (today, 7 days, 30 days, all) and by project; select several or all of them, and they are imported one at a time with progress shown.
- Sessions already in Pocket are hidden unless you ask for them. An imported conversation is marked as imported in the list and opens with its whole history, ready to continue. After importing you can go on in Pocket or in the terminal, but not in both at the same time.
- It is reached from the new-conversation page once Claude Code or another agent is chosen, and from the top of the home list filtered to that agent. The Windows management window has a new Past sessions page (历史会话, Ctrl+6) with the same filters.

<table>
  <tr>
    <td width="50%"><img src="docs/images/v11-history-import.png" alt="Importing past sessions: filters by time and project, several at once" /></td>
    <td width="50%"><img src="docs/images/v11-imported-conversation.png" alt="An imported session continued on the phone" /></td>
  </tr>
</table>

### Finding what was said, and catching up

- **Full-text search.** The home search field matches titles and also searches, on the computer, everything you and the agents said in all conversations. A result opens its conversation at that message. "Find in conversation" in the conversation menu steps through matches in the open one.
- **Catching up.** Come back to a conversation after 3 minutes or more away and it tells you what happened meanwhile: how long you were gone, the files changed, the commands run and how many failed, the turns finished, and what is waiting for you. "Read from here" goes to the first message you have not seen. It is counted on the phone, with no request to the computer and no model.
- **The page across turns.** While you preview a page on the phone, the preview takes a picture of it after each turn that changed files. "Page changes" in the conversation menu lists these pictures in order; choose two to compare them side by side with a slider.
- **Feedback from the app.** Settings › About › Report a problem opens a GitHub issue with the app's version and the connection's state. It never includes a computer's name, a path or anything said in a conversation.

> The "next version" screenshots are real screens of the development build on the MuMu emulator. Project names and session titles in the import list are blurred. They show the Chinese interface.

---

## Added in recent versions

- **Terminals and page preview.** The conversation shows the terminals Codex is running, and they can be stopped from the phone. A `localhost` page on the computer can be previewed on the phone: tap or box-select elements, write a note, and hand them to Codex with pictures of each place. "Let Codex take a look" has a separate read-only Codex check the page against the project's code.
- **Following a request.** Choose "Follow this" on a message you sent, watch its progress in the Task centre on the home screen, and when it finishes, ask for changes or confirm it is done.
- **Interactive answers and picture comparison.** Supported answers let you adjust parameters and see a preview. The page preview can keep a picture from before a change and compare it with the current page. Several messages can be shared as an image, with sensitive parts covered first.
- **Reading.** Code review comment cards and offline formula typesetting are rendered natively. A reply is written out at an even pace as it is generated.
- **Language.** Simplified Chinese, English, or follow the system. Long-press the app icon to open a recent conversation from a shortcut.
- **Giving a conversation back.** After the phone leaves a conversation, an idle conversation is returned to the computer so that Codex Desktop can open it normally.
- **The Windows management window.** A sectioned sidebar and a Ctrl+K command palette, an option to keep the computer awake while tasks run, and the failing step and its cause shown when an installation fails.

Full notes for every version are on the [Releases](https://github.com/znjhahaha/Codex-Pocket/releases) page.

---

## Download and install

Download the computer and phone packages of the **same version** from [GitHub Releases](https://github.com/znjhahaha/Codex-Pocket/releases):

- **Windows `Setup.exe`** (recommended): double-click to install. An upgrade stages the new version, restarts Pocket's background processes (`pocket-supervisor` / `pocket-agent`) within a safe boundary and opens the new management window. **It does not interrupt Codex Desktop or a task in progress.**
- **Android `APK`**: for Android 9 (API 28) and later. Install over the existing app to upgrade; pairings and local drafts are kept.
- **Windows portable ZIP, source archive and SHA-256 list**: provided with each release.

> The latest release is on the [Releases](https://github.com/znjhahaha/Codex-Pocket/releases/latest) page; the phone can also download and install a new version from Settings › About › Check for updates. The Windows installer is not signed with a commercial Authenticode certificate yet, so Windows may warn about an unknown publisher on first run. All source code and build scripts are public, and you can build from source.

- **Follow updates with Obtainium.** In [Obtainium](https://github.com/ImranR98/Obtainium), add this repository, `https://github.com/znjhahaha/Codex-Pocket`; it takes the newest APK from Releases.
- **iPhone and Mac.** Only a preview (`v1.0.1-preview.2`) exists, it has to be signed by you before installing, and it has not been updated with the stable releases. See [apple/IOS-PREVIEW.md](apple/IOS-PREVIEW.md).

---

## Connect in three steps

1. **Install and start the computer side.** Make sure Codex already works on the computer, run `Setup.exe`, then open **Codex Pocket** from the Start menu.
2. **Click "Start connection" and follow the guide.** The local network is detected automatically; there is no IP address or network adapter to choose. You only decide whether to set up public access too (a Cloudflare tunnel, a relay on your own server, or none for now).
3. **Scan to pair.** When the route and Codex checks pass, a QR code is shown. Open Codex Pocket on the phone, scan it, confirm the computer's name, and choose a project. The first launch plays the ten-chapter tour, which can be replayed from the app's settings.

<table>
  <tr>
    <td width="50%"><img src="docs/images/v063-connection-choices.png" alt="Windows connection guide: choosing public access" /></td>
    <td width="50%"><img src="docs/images/v06-connection.png" alt="Windows connection overview" /></td>
  </tr>
</table>

### Ways to connect

| Route | When to use it | What it needs |
| --- | --- | --- |
| **Local network** | Phone and computer on the same Wi-Fi or LAN | The firewall allows Pocket's port on private networks; discovered automatically, lowest latency |
| **Temporary Cloudflare tunnel** | Occasionally away, no server to prepare | The computer can reach Cloudflare; one click to start, the address may change after a restart |
| **Tunnel on a fixed domain** | Regular use away from home with a stable address | A Cloudflare account, a domain and a restricted API token (stored encrypted on the computer) |
| **Your own encrypted relay** | You have a VPS and want full control | Ubuntu or Debian, SSH, a domain and ports 80/443; the desktop app verifies the fingerprint and deploys or rolls back over SSH |

In automatic mode Pocket **prefers the local network when both devices are on it and switches to the public route when they are not**. When the route changes, it verifies the same computer's certificate and authorisation before resuming, and does not resend a write that was not confirmed.

---

## Where Codex runs

On the phone, the execution location can be a paired computer, the phone itself, or a Linux host over SSH. Projects, conversations and usage follow the chosen location.

<p align="center">
  <img src="docs/images/v071-locations.png" width="85%" alt="Execution locations: computer, this phone, SSH host" />
</p>

### 1. A Windows computer (following the desktop, or a standalone CLI)

- **Following the desktop (default).** Pocket starts Codex Desktop if it is not running and always shares its native conversations. Reconnecting the phone does not move a desktop conversation to the CLI.
- **Standalone CLI and handing back.** Choose the standalone CLI when you want an independent runtime. An existing CLI conversation can be handed back to the desktop once it is idle: Pocket releases its subscription and checks that the conversation is free before the desktop takes it. It never kills an external CLI process.

### 2. A Linux server over SSH

- Add a Linux SSH location on the phone. Pocket deploys and upgrades its background runtime there as a signed, verified static musl build, so Codex tasks can run on a development server without a Windows computer. Build notes: [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

### 3. This phone

- In builds that include the on-device runtime, the phone itself is an execution location: model providers are configured in the manner of CC Switch, available models are discovered, and local project workspaces are imported and exported as archives.

---

## Architecture

Every part, including the deployment templates, is open source under the MIT License:

| Directory | Stack | Responsibility |
| --- | --- | --- |
| `android/app` | Kotlin · Jetpack Compose (own `ui.kit`, no Material) · Room · OkHttp · Markwon | The mobile interface and motion, conversations and sub-agents, diff review, Ideas and widgets, usage charts, the assistant, on-device and SSH locations, other agents and teams, importing past sessions, full-text search |
| `android/wire` | Kotlin | WSS, end-to-end TLS, device pairing, the SSH Linux runtime, message synchronisation |
| `crates/agent` · `bridge` · `cli-adapter` | Rust (edition 2024) · Tokio | The Windows/Linux helper, the stdio bridge to Codex Desktop, approval arbitration between two ends, the native CLI daemon adapter, usage collection; hosting other agents, coordinating team members, conversations working together, full-text search |
| `crates/acp-adapter` | Rust · Tokio | Presents an ACP agent such as Claude Code as a Codex app-server: one Pocket conversation is one ACP session, with approvals, modes, queueing, compaction and importing past sessions |
| `crates/core` · `tunnel` · `network` · `relay` | Rust | The conversation state machine, the end-to-end TLS tunnel, racing and switching between routes, the ciphertext relay |
| `crates/runtime-host` · `runtime-ipc` · `p2p` and `native/p2p` | Rust · C++ · CMake | The standalone runtime host, its IPC protocol, the P2P DataChannel layer |
| `desktop` | Tauri 2 · React 19 · TypeScript · Vite | The Windows management window, the connection guide, the tray, the supervisor and the recoverable updater, the Teams and Past sessions pages |
| `deploy` · `scripts` | Docker · Caddy · PowerShell · Python | The relay container template, signed packaging and release, cross-platform build and end-to-end test scripts |

---

## FAQ

<details>
<summary><strong>Does closing the Windows management window disconnect the phone?</strong></summary>

No. Pocket keeps running in the tray and in the background. Remote control stops only when you choose "Pause connection". With start at sign-in enabled, the background and the tray start by themselves without opening a window.
</details>

<details>
<summary><strong>After upgrading, why does the phone still say some new features are unavailable?</strong></summary>

Compare "installed on the computer" with "running bridge version" on the management page. The installer restarts Pocket's background safely, but it does not kill a Codex Desktop process that is busy with a task. Once the task is finished, quit Codex normally and open it again to load the new bridge. Do not start `pocket-bridge.exe` yourself; the desktop app starts it.
</details>

<details>
<summary><strong>Why is Fast unavailable or greyed out?</strong></summary>

Fast needs three things at once: the native runtime exposes the setting, the chosen model declares a speed tier, and the conversation is in a state that allows the change. When one is missing, the interface says which.
</details>

<details>
<summary><strong>Does editing or rewinding a message on the phone undo the code changes?</strong></summary>

No. Editing or rewinding only affects the native conversation history. **File changes already written to disk are not undone.**
</details>

<details>
<summary><strong>What if a picture in an old conversation does not open?</strong></summary>

The app first restores pictures embedded in the native history, also reads local temporary files, retries on failure and keeps an offline cache. If the original is gone from both the native history and the computer, the interface says so.
</details>

<details>
<summary><strong>Do I have to hand over an API key or grant extra permissions?</strong></summary>

No. Pocket uses the Codex configuration and permissions already on your computer. The phone receives no API key, and a relay forwards only end-to-end encrypted bytes. The pairing QR code contains device authorisation: do not publish it or send it to anyone.
</details>

<details>
<summary><strong>(Next version) How do I get Claude Code into "Who does the work"?</strong></summary>

Install Claude Code on the computer and sign in, then install its ACP adapter: `npm install -g @agentclientprotocol/claude-agent-acp`. Once the computer side is on the new version, Claude Code can be chosen when you start a conversation on the phone. Other agents only need their own command-line program. Pocket looks for them on `PATH` and in the usual install folders of npm, pnpm, Bun, Scoop and others, and it never runs a program just to find one. An agent Pocket does not know can be added in `%LOCALAPPDATA%\CodexPocket\agent\agents.json` on the computer (an array whose entries have `id`, `name`, `command` and `args`). The phone cannot add or change an entry.
</details>

<details>
<summary><strong>(Next version) Whose quota do other agents and teams use?</strong></summary>

Yours: the accounts you signed in with on the computer. Pocket provides no model. Each team member is a conversation of its own, so members working at the same time each use their agent's quota at the same time, and the lead's summary is one more turn. If you do not want it, turn off the summary in the team's rules.
</details>

<details>
<summary><strong>(Next version) Can I still continue an imported Claude Code session in the terminal?</strong></summary>

Yes. Importing lets Pocket read the session; the session stays in Claude Code, and you can go on from either side. Just do not talk in both at the same time, or both will write to the same session. Importing the same session again opens the conversation Pocket already has.
</details>

---

## Development, deployment and further documents

Most of these documents are in Chinese.

- [Windows installation, upgrade and recovery](docs/windows-user-guide.md)
- [Building from source, development and tests](docs/DEVELOPMENT.md)
- [Deploying your own relay](deploy/README.md)
- [Wire protocol and error handling](docs/WIRE.md)
- [CI and release process](docs/V06-RELEASE.md) · [Project history and acceptance records](docs/STATUS.md)
- [MIT License](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)

---

## Feedback

Report problems and request features in [Issues](https://github.com/znjhahaha/Codex-Pocket/issues). When reporting a problem, include the phone app's version (Settings › About), the computer side's version (the Windows management window) and the steps to reproduce it.

---

## Community

This project supports the values of the [LINUX DO](https://linux.do/) community: sincerity, friendliness, unity and professionalism, and the sharing of open-source work.
