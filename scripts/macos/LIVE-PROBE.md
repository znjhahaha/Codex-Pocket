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

Upload **only `result.json`** from that output directory, including on a nonzero exit. `launch.startupOutput` contains sanitized startup output; after a natural signal exit, `crash` contains any matching scratch crash evidence. Text excerpts have `text` and `truncated`. Raw pipes remain capped at 64 KiB per stream; redaction runs before an 8 KiB excerpt limit retains the beginning and end. Messages, function/exception/service names and source-file basename/line remain useful; directory paths, URLs, emails, credential fields, key material and token-like values are redacted. Terminal controls are removed. Raw output and dumps are deleted with scratch. Never upload the scratch tree, dumps or wire payloads.

**Exit 2 means an acceptance gate remains open**, including a successful initialize with no verified inventory contract. Exit 1 means cleanup was not confirmed. The Rust test's success means it collected evidence; it does not mean desktop compatibility passed. Do not turn the nonzero acceptance result into a reported success. A rerun needs a new output directory.

## What runs

1. Build the existing agent library test binary with publisher `2DC432GLL2` pinned and a small native isolation checker. Run the checker's synthetic path-classification self-test. Check the runner's GUI-session readiness without reading window titles or accounts.
2. Mount the official DMG read-only, copy `ChatGPT.app` to a private `/private/tmp` tree, detach, and verify the copied app's deep/strict Apple signature, publisher, bundle identifier and Gatekeeper assessment. Require version `26.1120.50957`, build `30866`; another build stops for source review. No signature, quarantine or system policy is altered.
3. Inspect the inert ASAR text for the known follower message names and socket-path helper. This is a bounded source observation; native code and dynamically constructed names remain unknown.
4. Launch the verified executable with empty home/user-data/config/cache/temp directories and an environment allowlist. `CODEX_ELECTRON_USER_DATA_PATH` selects the later JavaScript profile; `MAC_CHROMIUM_TMPDIR` selects Chromium's native scratch temp directory before that bootstrap. `HOME`, `CFFIXED_USER_HOME`, `CODEX_HOME` and `TMPDIR` remain set to scratch. The inherited Seatbelt profile denies existing home directories, user preferences, Keychain/account service lookup, and outbound IP traffic. Before launch, check that an owned marker in the runner home is unreadable, scratch data is readable, and credential-service ports are unreachable. If isolation cannot be verified, stop. Independent native checks before and inside the sandbox compare Foundation paths and environment values without opening those directories or emitting path strings.
5. Wait at most 45 seconds for the explicit isolated socket. The existing macOS adapter verifies socket ownership, kernel peer UID/PID/birth, the signed bundle image, and inode/identity readback. The peer must be the exact unreaped child the harness launched. No legacy endpoint fallback or unrelated desktop is eligible.
6. Use the production `Channel::initialize` with its production framing and request. Wait at most five seconds, decline client-discovery requests, and close. No account request, catalog process, owner/follow message, conversation creation/change, approval, model request, sign-in, consent interaction, or terms acceptance is performed. Stop and reap only the owned direct child; never terminate by process name or kill a process group. OS-created helpers remain confined to the disposable runner, which must be destroyed after the job.

After a natural signal exit, allow up to eight seconds for the app's own Crashpad writer. Search only scratch `home`, `user-data` and `tmp`, without following symlinks (at most 4,096 entries and 16 dump candidates). Match the minidump PID, process creation time and main executable to the launched app before reporting its exception and module annotations. Run at most one offline LLDB backtrace under the same sandbox; it loads the matched dump, never attaches or launches the app. No runner DiagnosticReports, real homes or account data are read.

## Locate the fatal frame after the warning-only excerpt

Run 46654092129 at `57af1a6` again ended with SIGTRAP, with 2,218 stderr bytes and no stdout. The excerpt now shows Keychain `paramErr -50`, login encryption unavailable, backupd XPC errors, a missing Dock dictionary and a final Crashpad memory-read warning. Signature, Gatekeeper, isolation and cleanup passed. These lines do not identify the fatal frame:

- Chromium's `trust_store_mac.cc` logs the failing `SecItemCopyMatching` and returns from certificate enumeration.
- `LoginDatabaseAsyncHelper::Initialize` logs encryption unavailable and returns failure; the line itself is not a fatal check.
- `DockPlistFromUserDefaults` logs the dictionary error and returns `nil`.
- Crashpad's `ProcessMemoryMac::ReadMapped` logs a warning when `mach_vm_read` fails and returns an empty result. It is a snapshot-reader failure, not the crashing app's assertion.

The redactor also mistook a credential-related source basename for a credential key. Source basename/line protection now runs before credential-field matching. Native log timestamps and `Domain=NSOSStatusErrorDomain` survive. A regression recreates the destructive ordering with `keychain_password_mac.mm:<line>` while still removing a real password on that same line.

Before and inside the sandbox, home and Application Support are `tmp_alias`; all environment matches are true, `setugid` is false and GUI visibility is true. These results explain the earlier false exact-string comparisons. They are **not isolation failures**. Foundation temp remains `other`; Chromium retains the explicit scratch temp override. No path check triggers a fallback or grants access.

The next experiment adds postmortem evidence, preserving launch and denials. Dispatch with a new output directory:

```bash
POCKET_MACOS_LIVE_PROBE=1 \
POCKET_MACOS_LIVE_OUTPUT="$PWD/.local/macos-live-probe-crash" \
bash scripts/macos/live-probe.sh
```

Read the corrected `launch.startupOutput.stderr`, then `crash`:

- `matched_launched_process` reports the Mach exception code/flags, fault module basename and offset, and sanitized `crashAnnotations`. The parser reads only module, exception, process-identity and Crashpad module-vector streams; it does not serialize memory or generic annotation dictionaries. Crashpad's macOS vector holds `__crash_info` messages and dyld errors, which can reveal a cause missing from stderr.
- `backtrace` reports the result of Apple's installed LLDB reading a private snapshot of that same dump. `.lldbinit` and embedded symbol scripts are disabled. `thread backtrace all -c 12` provides bounded frames under the original home/credential/network denials. Output uses the same bounded redactor; a 30-second timeout stops only the owned LLDB process. Tool completion alone is not proof of successful unwinding; inspect the output.
- `no_matching_scratch_dump` reports candidate count, bound/parse failures and whether the scan limit was reached. No fallback reads system or runner crash directories. This leaves a concrete dependency: the macOS owner needs an owned dump or crash-frame capture under the approved isolation. It does not establish that the follower protocol is absent.

The next decision uses a fatal annotation or faulting frame. If it identifies a safe scratch-path defect, fix that path. If the verified app requires a denied credential/service operation, record the isolation blocker and the required authorized environment; do not remove the denial. If startup reaches the authenticated socket, run the existing initializer unchanged. A supported-contract negative result requires actual protocol/server evidence, not these startup warnings.

Chromium's ARM64 `ImmediateCrash()` emits `brk #0`, producing SIGTRAP; fatal checks flush their diagnostic before invoking it. Native Mach-port bootstrap checks can use that path, but SIGTRAP does not select one failure. The shipped framework contains `mach_port_rendezvous_mac.cc` at file offset `0xfa080ba`, `bootstrap_check_in ` at `0xfa080d6`, and `Failed to initialize sandbox` at `0xebac36e`. These corroborate candidate native routes, not the failed run's cause.

Primary source at the existing pinned upstream revision:

- [ARM64 trap sequence](https://chromium.googlesource.com/chromium/src/+/21016a2e055da4d21cc0a1031f0513f9c5243244/base/immediate_crash.h), lines 88–94.
- [Fatal check flush and crash](https://chromium.googlesource.com/chromium/src/+/21016a2e055da4d21cc0a1031f0513f9c5243244/base/check.cc), lines 349–365.
- [Mach-port rendezvous check](https://chromium.googlesource.com/chromium/src/+/21016a2e055da4d21cc0a1031f0513f9c5243244/base/apple/mach_port_rendezvous_mac.cc), lines 153–160.
- Warning-return paths: [trust store](https://chromium.googlesource.com/chromium/src/+/21016a2e055da4d21cc0a1031f0513f9c5243244/net/cert/internal/trust_store_mac.cc), lines 724–734; [login database](https://chromium.googlesource.com/chromium/src/+/21016a2e055da4d21cc0a1031f0513f9c5243244/components/password_manager/core/browser/password_store/login_database_async_helper.cc), lines 111–123; [Dock preferences](https://chromium.googlesource.com/chromium/src/+/21016a2e055da4d21cc0a1031f0513f9c5243244/chrome/browser/mac/dock.mm), lines 164–171.
- Crashpad revision `162f40954627d34612791965fbe12112c19d615b`: [memory-read warning](https://chromium.googlesource.com/crashpad/crashpad/+/162f40954627d34612791965fbe12112c19d615b/util/process/process_memory_mac.cc), [macOS crash-message vectors](https://chromium.googlesource.com/crashpad/crashpad/+/162f40954627d34612791965fbe12112c19d615b/snapshot/mac/mach_o_image_annotations_reader.cc), and [module annotation layout](https://chromium.googlesource.com/crashpad/crashpad/+/162f40954627d34612791965fbe12112c19d615b/minidump/minidump_extensions.h). The minidump parser follows these structures; source copies are in `.local/apple-desktop-probe/crash-primary`.
- LLDB [core-file/no-init/before-file options](https://github.com/llvm/llvm-project/blob/main/lldb/tools/driver/Options.td) and [symbol-script setting](https://github.com/llvm/llvm-project/blob/main/lldb/source/Target/TargetProperties.td). These are standard offline-debugger controls; no debugger launch or attach is requested.

No app-launch environment, native guard, signature/peer requirement or home/credential/network denial changes in this revision. The coordinator dispatches and returns the sanitized report to the macOS owner. Native initialization and the supported follower contract remain separate open gates; stderr warnings cannot close either one.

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

Windows: **26 Python harness tests passed**, including source-filename/credential ordering, C++ symbol preservation, minidump identity/time/executable binding, malformed offsets, exclusion of unrelated memory streams, crash-annotation redaction, symlink exclusion, private dump-copy removal, missing-dump classification and cleanup-failure propagation. Existing actual subprocess capture, excerpt, environment and denial tests pass. The native guard and Rust adapter are unchanged. Real Crashpad capture and LLDB unwinding require the next macOS run; a synthetic minidump does not prove native crash attribution.
