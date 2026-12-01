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

Upload **only `result.json`** from that output directory, including on a nonzero exit. Alongside status, path classifications and exit/signal, `launch.startupOutput.stdout` and `.stderr` contain bounded sanitized startup excerpts. Each has `text` and `truncated`. Raw pipes remain capped at 64 KiB per stream; redaction runs before an 8 KiB excerpt limit retains the beginning and end. Messages, function/exception/service names and source-file basename/line remain useful; directory paths, URLs, emails, credential fields, key material and token-like values are redacted. Terminal controls are removed. The private files are deleted after this report is assembled. Never upload the scratch tree or wire payloads.

**Exit 2 means an acceptance gate remains open**, including a successful initialize with no verified inventory contract. Exit 1 means cleanup was not confirmed. The Rust test's success means it collected evidence; it does not mean desktop compatibility passed. Do not turn the nonzero acceptance result into a reported success. A rerun needs a new output directory.

## What runs

1. Build the existing agent library test binary with publisher `2DC432GLL2` pinned and a small native isolation checker. Run the checker's synthetic path-classification self-test. Check the runner's GUI-session readiness without reading window titles or accounts.
2. Mount the official DMG read-only, copy `ChatGPT.app` to a private `/private/tmp` tree, detach, and verify the copied app's deep/strict Apple signature, publisher, bundle identifier and Gatekeeper assessment. Require version `26.1120.50957`, build `30866`; another build stops for source review. No signature, quarantine or system policy is altered.
3. Inspect the inert ASAR text for the known follower message names and socket-path helper. This is a bounded source observation; native code and dynamically constructed names remain unknown.
4. Launch the verified executable with empty home/user-data/config/cache/temp directories and an environment allowlist. `CODEX_ELECTRON_USER_DATA_PATH` selects the later JavaScript profile; `MAC_CHROMIUM_TMPDIR` selects Chromium's native scratch temp directory before that bootstrap. `HOME`, `CFFIXED_USER_HOME`, `CODEX_HOME` and `TMPDIR` remain set to scratch. The inherited Seatbelt profile denies existing home directories, user preferences, Keychain/account service lookup, and outbound IP traffic. Before launch, check that an owned marker in the runner home is unreadable, scratch data is readable, and credential-service ports are unreachable. If isolation cannot be verified, stop. Independent native checks before and inside the sandbox compare Foundation paths and environment values without opening those directories or emitting path strings.
5. Wait at most 45 seconds for the explicit isolated socket. The existing macOS adapter verifies socket ownership, kernel peer UID/PID/birth, the signed bundle image, and inode/identity readback. The peer must be the exact unreaped child the harness launched. No legacy endpoint fallback or unrelated desktop is eligible.
6. Use the production `Channel::initialize` with its production framing and request. Wait at most five seconds, decline client-discovery requests, and close. No account request, catalog process, owner/follow message, conversation creation/change, approval, model request, sign-in, consent interaction, or terms acceptance is performed. Stop and reap only the owned direct child; never terminate by process name or kill a process group. OS-created helpers remain confined to the disposable runner, which must be destroyed after the job.

The app may need network access, consent, a GUI session or sign-in before exposing IPC. Those restrictions are retained; the harness does not repair them or authenticate an account.

## Capture the actual native failure after SIGTRAP

Run 46650461713 at `0dc2d5a` changed the previous exit 21 to **SIGTRAP (5)**. The app produced 2,099 stderr bytes without truncation and no stdout; the fixed marker list matched nothing. Those raw bytes were deleted, so the actual failing message is unavailable in that old report. Signature, Gatekeeper, isolation and cleanup passed.

Before and inside the sandbox, home and Application Support are `tmp_alias`; all environment matches are true, `setugid` is false and GUI visibility is true. These results explain the earlier false exact-string comparisons. They are **not isolation failures**. Foundation temp remains `other`; Chromium retains the explicit scratch temp override. No path check triggers a fallback or grants access.

The next revision changes diagnostics only: it retains sanitized text even when `launch.markers` is empty. Dispatch once with a new output directory:

```bash
POCKET_MACOS_LIVE_PROBE=1 \
POCKET_MACOS_LIVE_OUTPUT="$PWD/.local/macos-live-probe-error-excerpt" \
bash scripts/macos/live-probe.sh
```

Read `launch.startupOutput.stderr.text` first, then its `truncated` flag and `launch.capture.stderr` (the independent raw-capture bound/EOF). The 2,099-byte previous failure fits within the excerpt budget. The synthetic subprocess test proves an unknown native error, function and source line survive without a marker match. `no_recognized_startup_marker` describes only the marker list, not whether the excerpt contains a usable cause.

Chromium's ARM64 `ImmediateCrash()` emits `brk #0`, producing SIGTRAP; fatal checks flush their diagnostic before invoking it. Native Mach-port bootstrap checks can use that path, but SIGTRAP does not select one failure. The shipped framework contains `mach_port_rendezvous_mac.cc` at file offset `0xfa080ba`, `bootstrap_check_in ` at `0xfa080d6`, and `Failed to initialize sandbox` at `0xebac36e`. These corroborate candidate native routes, not the failed run's cause. The next excerpt must identify the failing message/function before changing launch or sandbox behavior.

Primary source at the existing pinned upstream revision:

- [ARM64 trap sequence](https://chromium.googlesource.com/chromium/src/+/21016a2e055da4d21cc0a1031f0513f9c5243244/base/immediate_crash.h), lines 88–94.
- [Fatal check flush and crash](https://chromium.googlesource.com/chromium/src/+/21016a2e055da4d21cc0a1031f0513f9c5243244/base/check.cc), lines 349–365.
- [Mach-port rendezvous check](https://chromium.googlesource.com/chromium/src/+/21016a2e055da4d21cc0a1031f0513f9c5243244/base/apple/mach_port_rendezvous_mac.cc), lines 153–160.

No launch environment, native guard, signature/peer requirement or home/credential/network denial changes in this revision. A failure at a denied operation remains evidence of the harness boundary; no bypass is added. The coordinator dispatches and returns the sanitized report to the macOS owner for the named failure. A screenshot is authorized if a live isolated window later supplies useful evidence; this early-exit revision uses the already observed stderr channel.

## Previous native temp correction

Run 46646222632 at `b14f270` verified signature, Gatekeeper, isolation and cleanup. The app exited before the socket with natural exit code **21**, no signal, zero stdout bytes and 443 stderr bytes (complete, no recognized markers). The three Foundation path comparisons were false; the GUI session was visible inside the sandbox. The private output was deleted, so its exact diagnostic cannot be recovered from `result.json`.

Chromium's primary source defines 21 as `CHROME_RESULT_CODE_PROFILE_IN_USE`. `AcquireProcessSingleton` returns it for both an existing owner and `LOCK_ERROR`; it therefore does not establish that another process owns this empty profile. The lock setup creates a private temporary socket directory through `ScopedTempDir` → `CreateNewTempDirectory` → `GetTempDir`. On macOS, `GetTempDir` uses **`MAC_CHROMIUM_TMPDIR`** before falling back to `NSTemporaryDirectory()`. Setting only `TMPDIR` does not select the first branch.

The shipped executable imports `_ChromeMain`. Its `Codex Framework` contains the native singleton failure strings and `MAC_CHROMIUM_TMPDIR`, corroborating this source route. The correction supplied that supported override as `<scratch>/tmp`, already allowed by the unchanged sandbox. CI then changed to SIGTRAP as recorded above. This supports the correction's relevance without identifying the previous failed syscall. No lock was removed or permission broadened.

Compare these fields:

- `pathChecksBeforeSandbox` and `pathChecks`: the same native checker and allowlisted environment, before and inside the launch sandbox. The existing three `foundation*Isolated` booleans retain their exact-string semantics. **False alone does not distinguish a `/tmp` spelling alias from another location.** New `foundation*Location` values are `expected`, `tmp_alias`, `other`, or `unavailable`. They are lexical comparisons, not filesystem identity claims.
- `homeEnvironmentMatches`, `fixedHomeEnvironmentMatches`, `tempEnvironmentMatches`, `chromiumTempEnvironmentMatches`: whether the native checker received each exact scratch override. Together with `setugid`, these separate environment loss or credential-taint handling from native path selection. No environment values are emitted. Apple's published CoreFoundation source ignores `CFFIXED_USER_HOME` when `issetugid()` is true; a false Foundation comparison alone does not establish that condition on this runner.
- `launch.stateBeforeCleanup`, `exitCode`, `exitCodeMeaning`, `signal`, `signalNumber`: natural process state captured before harness cleanup. The fixed meaning for code 21 includes both profile-use and singleton-creation failure.
- `launch.markers`: recognizes native singleton and JavaScript policy/bootstrap families. `startupOutput` preserves sanitized diagnostics independently of whether a marker matches.
- `launch.capture`: captured byte counts, truncation and EOF for each stream. `captureFailed` and `no_recognized_startup_marker` retain uncertainty; truncated captures cannot rule out a later diagnostic. Inherited output descriptors are closed after a bounded drain, without killing their other owners.

If native startup reaches the socket, the existing authenticated initializer remains the next gate. An app that stays alive without a socket leaves endpoint/UI readiness unresolved. No sign-in cause follows from these results.

### Primary and shipped evidence

Chromium source snapshot: `21016a2e055da4d21cc0a1031f0513f9c5243244` (upstream reference, not a claimed exact Owl source revision):

- [Result-code definitions](https://chromium.googlesource.com/chromium/src/+/21016a2e055da4d21cc0a1031f0513f9c5243244/chrome/common/chrome_result_codes.h) and [the base value 5](https://chromium.googlesource.com/chromium/src/+/21016a2e055da4d21cc0a1031f0513f9c5243244/content/public/common/result_codes.h).
- [AcquireProcessSingleton](https://chromium.googlesource.com/chromium/src/+/21016a2e055da4d21cc0a1031f0513f9c5243244/chrome/app/chrome_main_delegate.cc), lines 592–644; [socket-directory creation](https://chromium.googlesource.com/chromium/src/+/21016a2e055da4d21cc0a1031f0513f9c5243244/chrome/browser/process_singleton_posix.cc), lines 1041–1048.
- [Native macOS temp selection](https://chromium.googlesource.com/chromium/src/+/21016a2e055da4d21cc0a1031f0513f9c5243244/base/files/file_util_apple.mm), lines 29–50; [temporary-directory caller](https://chromium.googlesource.com/chromium/src/+/21016a2e055da4d21cc0a1031f0513f9c5243244/base/files/file_util_posix.cc), lines 1271–1279.
- [Apple's published CoreFoundation implementation](https://github.com/apple-oss-distributions/CF/blob/main/CFPlatform.c): `_CFCopyHomeDirURLForUser`. This is historical source; the new checker measures the actual runner behavior.

In the pinned app's `Contents/Frameworks/Codex Framework.framework/Versions/158.0.8127.89/Codex Framework`, ordinary read-only byte inspection found `MAC_CHROMIUM_TMPDIR` at file offset `0xfa07dd7`, the socket-directory failure string at `0xf9e14e1`, and the singleton-creation failure string at `0xea3febe`. These are static observations, not a trace of the failed run. REA opened the Mach-O; native decompilation was unavailable on this Windows host, and the session was closed. Local upstream source copies are under `.local/apple-desktop-probe/exit21-primary`.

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

Module 92272's current and legacy socket helpers are referenced by the Node permission allowlist in chunk 35; that caller does not open a listener. The two `net.createServer` sites inspected in chunk 916 belong to computer-use approval and browser-use pipes, not the old follower service. Native addon inventory includes device/HID/serial bindings, SQLite, PTY and Objective-C bridging. The observed linked Owl binding is for update policies. No external follower listener or replacement inventory contract was established from those routes; native follower-protocol implementation remains untraced. Renderer port transfer and generation checks are retained, not bypassed or emulated.

Focused REA analysis parsed the policy, bootstrap and preload sources without parse failures (retained evidence `ev_616d4056e46e5ab1cf3760f00045887b5fb4649562baddd37c02c921a09afa0c`). Its application graph is partial because sources outside that selection and semantic unknowns remain; direct reads of the referenced callers provide the route details above. No shipped JavaScript was executed on Windows.

## Local checks

```bash
cargo test --locked -p pocket-agent --lib native::desktop_ipc::
python3 -m unittest discover -s scripts/macos -p test_live_probe.py -v
```

Windows: **18 Python harness tests passed**, including a real subprocess with unknown startup text, retention of native function/service/exception/source-line information, redaction of credentials/paths/URLs/token-like values, terminal-control removal, UTF-8 limits and head/tail retention after redaction. Existing capture-drain, cleanup, path classification, environment and denial tests pass. The native guard/self-test ran successfully in CI 46650461713 and is unchanged. Rust is unchanged; no broader regression suite was repeated. The new report excerpt needs the next real macOS run.
