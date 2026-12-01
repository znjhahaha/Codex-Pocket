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

Upload **only `result.json`** from that output directory, including on a nonzero exit. The report contains fixed status codes, booleans, counts and the pinned version. It contains no paths, process IDs, socket messages, client IDs, account information or application output.

**Exit 2 means an acceptance gate remains open**, including a successful initialize with no verified inventory contract. Exit 1 means cleanup was not confirmed. The Rust test's success means it collected evidence; it does not mean desktop compatibility passed. Do not turn the nonzero acceptance result into a reported success. A rerun needs a new output directory.

## What runs

1. Build the existing agent library test binary with publisher `2DC432GLL2` pinned and a small native isolation checker. Check the runner's GUI-session readiness without reading window titles or accounts.
2. Mount the official DMG read-only, copy `ChatGPT.app` to a private `/private/tmp` tree, detach, and verify the copied app's deep/strict Apple signature, publisher, bundle identifier and Gatekeeper assessment. Require version `26.1120.50957`, build `30866`; another build stops for source review. No signature, quarantine or system policy is altered.
3. Inspect the inert ASAR text for the known follower message names and socket-path helper. This is a bounded source observation; native code and dynamically constructed names remain unknown.
4. Launch the verified executable with empty `HOME`, `CFFIXED_USER_HOME`, `CODEX_HOME`, user-data/config/cache/temp directories, and an environment allowlist. The inherited Seatbelt profile denies existing home directories, user preferences, Keychain/account service lookup, and outbound IP traffic. Before launch, check that an owned marker in the runner home is unreadable, scratch data is readable, and credential-service ports are unreachable. If isolation cannot be verified, stop.
5. Wait at most 45 seconds for the explicit isolated socket. The existing macOS adapter verifies socket ownership, kernel peer UID/PID/birth, the signed bundle image, and inode/identity readback. The peer must be the exact unreaped child the harness launched. No legacy endpoint fallback or unrelated desktop is eligible.
6. Use the production `Channel::initialize` with its production framing and request. Wait at most five seconds, decline client-discovery requests, and close. No account request, catalog process, owner/follow message, conversation creation/change, approval, model request, sign-in, consent interaction, or terms acceptance is performed. Stop and reap only the owned direct child; never terminate by process name or kill a process group. OS-created helpers remain confined to the disposable runner, which must be destroyed after the job.

The app may need network access, consent, a GUI session or sign-in before exposing IPC. Those restrictions are retained; the harness does not repair them or authenticate an account.

## Interpret the result

| Status | Evidence and next owner |
| --- | --- |
| `artifact_*` | Download, mount, trust, identity or version gate failed. Coordinator retains the report; macOS owner investigates that exact stage before another launch |
| `isolation_unavailable` | The profile/checker could not establish the requested isolation. macOS owner fixes the harness; do not remove denials to force a pass |
| `gui_session_unavailable` | Independent GUI-session check was false and no socket appeared. Coordinator needs a disposable Mac GUI session for the next attempt |
| `launched_app_exited_before_socket` / `socket_not_observed` | No endpoint was observed from this launch. This does not prove a login requirement. A Mac operator must inspect the isolated app's startup/UI with user consent; no account is supplied by this harness |
| `peer_verification_*` | No authenticated channel established. macOS owner compares native identity/trust behavior; do not relax it |
| `initialize_rejected` | The authenticated app rejected Pocket's exact current initialize request. macOS owner must establish the replacement protocol from that artifact |
| `initialize_protocol_mismatch` | A response did not meet Pocket's required shape. macOS owner investigates the shipped contract |
| `initialize_unconfirmed` | Timeout or disconnect; no protocol success inferred. `adapter.initialize` distinguishes them |
| `inventory_contract_unverified` | Peer and current initialize succeeded. No source-evidenced read-only inventory/owner contract was available, so same-conversation acceptance remains open |
| `cleanup_incomplete` | Owned-child stop, detach or scratch cleanup could not be confirmed. Coordinator disposes of the runner; do not reuse it |

## Source finding and remaining boundary

The inspected `26.1120.50957` Mac ASAR has 10,730 packaged `.js`, `.mjs`, `.cjs` and `.json` files. None contains `thread-owner-discovery`, `thread-stream-following-changed` or `thread-stream-state-changed`. Module 92272 in `.vite/build/early-bootstrap-824-2ecd0bf923d56c72.js` still contains the observed socket-path helper. The existing Pocket adapter depends on those follower messages and stream version 13 after initialize. The presence of the path helper does not establish a listener, and absence from text does not establish absence from native code.

No replacement inventory request was identified. Sending guessed method names or manufacturing a conversation would provide misleading evidence. This checkpoint therefore probes only the authenticated production initializer and leaves inventory explicitly unverified. The macOS owner must establish a supported read-only inventory/owner contract from the actual server implementation before extending the probe. Same-thread history, send, interrupt, approval and reconnect still require separately authorized acceptance with an existing conversation.

## Local checks

```bash
cargo test --locked -p pocket-agent --lib native::desktop_ipc::
python3 -m unittest discover -s scripts/macos -p test_live_probe.py -v
```

Windows: 11 Rust adapter/probe tests and 8 Python harness tests passed. The native checker, Seatbelt profile, signed launch and live Rust test require macOS; they have not run on this host. No production Pocket or Codex state was changed on Windows.
