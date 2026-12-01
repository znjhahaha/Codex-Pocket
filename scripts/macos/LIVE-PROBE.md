# Probe the signed desktop without an account

On a **disposable GitHub-hosted macOS runner**, from this repository:

```bash
POCKET_MACOS_LIVE_PROBE=1 bash scripts/macos/live-probe.sh
```

Requires Rust, Xcode command-line tools, Python 3 and the ordinary root workspace build dependencies used by `check.sh`. Uses the existing `CARGO_TARGET_DIR`, or `.local/apple-target`, with debug information and incremental builds disabled. No workflow changes are included. The coordinator owns dispatch.

Optional inputs:

| Variable | Meaning |
| --- | --- |
| `POCKET_CODEX_DMG` | Existing official DMG, still verified before launch; otherwise downloads the official HTTPS endpoint |
| `POCKET_MACOS_LIVE_OUTPUT` | New report directory; default `.local/macos-live-probe`. It must not exist |

Upload **only `result.json`** from that output directory, including on a nonzero exit. The report contains fixed status/marker codes, booleans, byte counts, exit code/signal and the pinned version. It contains no paths, process IDs, socket messages, client IDs, account information or application output. Stdout/stderr are drained into private scratch files capped at 64 KiB each, classified locally, then deleted. Excess output is drained and discarded so capture cannot block the app. Never upload the scratch tree.

**Exit 2 means an acceptance gate remains open**, including a successful initialize with no verified inventory contract. Exit 1 means cleanup was not confirmed. The Rust test's success means it collected evidence; it does not mean desktop compatibility passed. Do not turn the nonzero acceptance result into a reported success. A rerun needs a new output directory.

## What runs

1. Build the existing agent library test binary with publisher `2DC432GLL2` pinned and a small native isolation checker. Check the runner's GUI-session readiness without reading window titles or accounts.
2. Mount the official DMG read-only, copy `ChatGPT.app` to a private `/private/tmp` tree, detach, and verify the copied app's deep/strict Apple signature, publisher, bundle identifier and Gatekeeper assessment. Require version `26.1120.50957`, build `30866`; another build stops for source review. No signature, quarantine or system policy is altered.
3. Inspect the inert ASAR text for the known follower message names and socket-path helper. This is a bounded source observation; native code and dynamically constructed names remain unknown.
4. Launch the verified executable with empty `HOME`, `CFFIXED_USER_HOME`, `CODEX_HOME`, `CODEX_ELECTRON_USER_DATA_PATH`, user-data/config/cache/temp directories, and an environment allowlist. The shipped bootstrap explicitly overwrites `--user-data-dir`; its observed environment override now also selects the owned scratch profile. The inherited Seatbelt profile denies existing home directories, user preferences, Keychain/account service lookup, and outbound IP traffic. Before launch, check that an owned marker in the runner home is unreadable, scratch data is readable, and credential-service ports are unreachable. If isolation cannot be verified, stop. An independent Foundation check under that same profile reports only whether its home, Application Support and temporary-directory strings select scratch, plus GUI-session availability. It opens none of those directories. An unavailable diagnostic does not silently become a successful path check.
5. Wait at most 45 seconds for the explicit isolated socket. The existing macOS adapter verifies socket ownership, kernel peer UID/PID/birth, the signed bundle image, and inode/identity readback. The peer must be the exact unreaped child the harness launched. No legacy endpoint fallback or unrelated desktop is eligible.
6. Use the production `Channel::initialize` with its production framing and request. Wait at most five seconds, decline client-discovery requests, and close. No account request, catalog process, owner/follow message, conversation creation/change, approval, model request, sign-in, consent interaction, or terms acceptance is performed. Stop and reap only the owned direct child; never terminate by process name or kill a process group. OS-created helpers remain confined to the disposable runner, which must be destroyed after the job.

The app may need network access, consent, a GUI session or sign-in before exposing IPC. Those restrictions are retained; the harness does not repair them or authenticate an account.

## Next experiment after the first real launch

Run 46642084267 at `e4a0b82` verified signature, Gatekeeper and isolation, with `guiSession: true`. The app exited before creating the selected socket, and its process was stopped. Output was discarded in that revision, so **the cause is unresolved**. That result establishes neither follower incompatibility nor a login requirement.

Dispatch this revision with a new output directory, for example:

```bash
POCKET_MACOS_LIVE_PROBE=1 \
POCKET_MACOS_LIVE_OUTPUT="$PWD/.local/macos-live-probe-diagnostics" \
bash scripts/macos/live-probe.sh
```

This keeps the proven denials unchanged and adds the source-observed profile override. Compare these fields:

- `pathChecks`: native Foundation path selection and GUI-session availability under the launch sandbox. False means that native default still selects somewhere outside the expected scratch path; it does not grant access there.
- `launch.stateBeforeCleanup`, `exitCode`, `signal`, `signalNumber`: natural process state captured before the harness terminates it. A later cleanup signal is never reported as an app crash.
- `launch.markers`: fixed observations such as `filesystem_permission_denied`, `startup_policy_read_failed`, `desktop_network_requirements_failed`, `dynamic_library_load_failed`, or `chromium_fatal_reported`. Marker presence identifies a reported failure family, not its full cause. No matched log line is copied.
- `launch.capture`: captured byte counts, truncation and EOF for each stream. `captureFailed` and `no_recognized_startup_marker` retain uncertainty; truncated captures cannot rule out a later diagnostic. Inherited output descriptors are closed after a bounded drain, without killing their other owners.

If the profile blocks native startup, retain that as a harness limitation. The macOS owner must use the specific captured marker/path-check combination to justify any later narrow scratch-only allowance. No new filesystem, preference, credential-service or network allowance is made in this revision. If the app reaches a socket, the existing authenticated initialize experiment runs unchanged. If it remains alive without a socket, the remaining question is endpoint availability/UI readiness; no login cause is assumed.

## Interpret the result

| Status | Evidence and next owner |
| --- | --- |
| `artifact_*` | Download, mount, trust, identity or version gate failed. Coordinator retains the report; macOS owner investigates that exact stage before another launch |
| `isolation_unavailable` | The profile/checker could not establish the requested isolation. macOS owner fixes the harness; do not remove denials to force a pass |
| `gui_session_unavailable` | Independent GUI-session check was false and no socket appeared. Coordinator needs a disposable Mac GUI session for the next attempt |
| `launched_app_exited_before_socket` / `socket_not_observed` | Inspect sanitized `launch` and `pathChecks` to distinguish startup failure families before changing the harness. No login or protocol conclusion follows from the missing socket. If these checks are inconclusive, the macOS owner needs a consented inspection of the isolated app's UI |
| `peer_verification_*` | No authenticated channel established. macOS owner compares native identity/trust behavior; do not relax it |
| `initialize_rejected` | The authenticated app rejected Pocket's exact current initialize request. macOS owner must establish the replacement protocol from that artifact |
| `initialize_protocol_mismatch` | A response did not meet Pocket's required shape. macOS owner investigates the shipped contract |
| `initialize_unconfirmed` | Timeout or disconnect; no protocol success inferred. `adapter.initialize` distinguishes them |
| `inventory_contract_unverified` | Peer and current initialize succeeded. No source-evidenced read-only inventory/owner contract was available, so same-conversation acceptance remains open |
| `cleanup_incomplete` / `private_capture_cleanup_incomplete` | Owned-child stop, private-reader cleanup, detach or scratch cleanup could not be confirmed. Coordinator disposes of the runner; do not reuse it |

## Source finding and remaining boundary

The inspected `26.1120.50957` Mac ASAR has 10,730 packaged `.js`, `.mjs`, `.cjs` and `.json` files. None contains `thread-owner-discovery`, `thread-stream-following-changed` or `thread-stream-state-changed`. Module 92272 in `.vite/build/early-bootstrap-824-2ecd0bf923d56c72.js` still contains the observed socket-path helper. The existing Pocket adapter depends on those follower messages and stream version 13 after initialize. The presence of the path helper does not establish a listener, and absence from text does not establish absence from native code.

No replacement inventory request was identified. Sending guessed method names or manufacturing a conversation would provide misleading evidence. This checkpoint therefore probes only the authenticated production initializer and leaves inventory explicitly unverified. The macOS owner must establish a supported read-only inventory/owner contract from the actual server implementation before extending the probe. Same-thread history, send, interrupt, approval and reconnect still require separately authorized acceptance with an existing conversation.

The follow-up trace establishes a different internal route in the shipped source:

| Shipped source | Observed route or startup condition |
| --- | --- |
| `early-bootstrap.js`, module 10478 | Initializes Node network permissions before calling `startBootstrap`; catch logs `Desktop network requirements prevented startup` and exits 1 |
| `early-bootstrap-35-c1d13836cf337771.js`, module 38878 | Creates `CODEX_HOME`, prepares the CLI and reads its startup policy before validating network permissions. Its failure path logs `Desktop startup policy read failed` and may open a recovery dialog; no dialog action is taken by the probe |
| `early-bootstrap-719-1af1d86b850b5496.js`, modules 45226 → 57492 | `startBootstrap` loads module 57492, which calls `app.setPath("userData", ...)`, selecting `CODEX_ELECTRON_USER_DATA_PATH` when set. The command-line path alone does not bind this later override |
| `preload.js` | Transfers renderer MessagePorts on `codex_desktop:connect-app-host` and `codex_desktop:connect-app-server-manager` |
| `early-bootstrap-916-5cf181a62de3d3c8.js`, modules 22631, 12887 and 37390 | Validates the renderer sender, binds the manager port to the current generation, and uses `MessageChannelMain` plus `utilityProcess.fork` to launch `app-server-host.js` |
| `early-bootstrap-7-6ca1370a6a70ee99.js`, module 29232 | RPC transport uses native MessagePort structured-clone messages, not Pocket's little-endian JSON stream framing |
| `app-server-host.js` | Receives `bootstrap`, `open-connection`, `admit` and renderer messages on `process.parentPort`, with transferred ports and generation checks |
| `app-server-host.js` and bootstrap chunk 824 | Optional Unix `app-server-control.sock` WebSocket **client** requires `CODEX_APP_SERVER_USE_LOCAL_DAEMON=1` and a compatible installed daemon. This is not the observed external follower server; the probe never enables it |

Module 92272's current and legacy socket helpers are referenced by the Node permission allowlist in chunk 35; that caller does not open a listener. The two `net.createServer` sites inspected in chunk 916 belong to computer-use approval and browser-use pipes, not the old follower service. Native addon inventory includes device/HID/serial bindings, SQLite, PTY and Objective-C bridging. The observed linked Owl binding is for update policies. No external follower listener or replacement inventory contract was established from those routes; native framework internals remain unexamined. Renderer port transfer and generation checks are retained, not bypassed or emulated.

Focused REA analysis parsed the policy, bootstrap and preload sources without parse failures (retained evidence `ev_616d4056e46e5ab1cf3760f00045887b5fb4649562baddd37c02c921a09afa0c`). Its application graph is partial because sources outside that selection and semantic unknowns remain; direct reads of the referenced callers provide the route details above. No shipped JavaScript was executed on Windows.

## Local checks

```bash
cargo test --locked -p pocket-agent --lib native::desktop_ipc::
python3 -m unittest discover -s scripts/macos -p test_live_probe.py -v
```

Windows: the earlier 11 Rust adapter/probe tests remain applicable because Rust is unchanged. This diagnostic revision passed 11 Python harness tests, including actual dual-pipe overflow/draining, bounded cleanup when a writer remains open, fixed-marker redaction and natural signal/exit reporting. Shell syntax and scoped diff checks passed. The original native guard/profile passed CI 46642084267; the new Foundation path checker, profile override and captured launch need the next macOS run. No production Pocket or Codex state was changed on Windows.
