# macOS implementation checkpoint

Date: 2026-12-01. Shared worktree: `C:\Users\82206\.codex\worktrees\apple-port\codex2`.

Current diagnostic correction follows the live probe at `57af1a6` (CI 46654092129); the shared branch was `e6c96b0` during this work. The coordinator owns committing/pushing, macOS dispatch and independent review. No Mac was available to this owner. This owner created no descendants and made no commits or pushes.

## Attribute the crash after the warning-only excerpt

CI 46654092129 at `57af1a6` again ended with **SIGTRAP (5)**. Its 2,218-byte stderr excerpt shows Keychain `paramErr -50`, unavailable login encryption, backupd XPC errors, a missing Dock dictionary and a Crashpad `mach_vm_read` warning. Signature, Gatekeeper, isolation and cleanup passed. Both path probes still report home/support `tmp_alias`, temp `other`, matching overrides, `setugid` false and GUI true. These path aliases are not isolation failures. Evidence: `.local/apple-ci/macos-live-57af1a6/result.json`.

Primary source distinguishes those warnings from the fatal cause: trust-store lookup returns after its error, login-database initialization returns failure, Dock lookup returns `nil`, and Crashpad's memory reader returns an empty mapping. No visible line establishes the SIGTRAP cause. The credential regex also consumed one source filename and its whole message; source basename/line protection now precedes credential matching, with a regression for `keychain_password_mac.mm:<line>`. Native timestamps and the OS error domain remain readable while actual passwords still redact.

The new evidence channel reads the app's own scratch Crashpad dump after a natural signal exit. It waits at most eight seconds, scans only scratch home/user-data/tmp with bounded entries/candidates and no symlink traversal, then binds PID, process creation time and main executable to this launch. It reports exception code/flags, fault module basename/offset and sanitized module-vector crash messages (`__crash_info`/dyld). It skips generic annotation dictionaries and memory streams. A private copy supports one offline LLDB backtrace under the original sandbox, with init files and embedded symbol scripts disabled; it never attaches to or relaunches a process. LLDB has a 30-second bound, captured/redacted output, and owned-process cleanup. Raw dumps are never uploaded and are removed with scratch.

Missing or unparseable dumps and failed/blocked unwinding are explicit results. The remaining dependency is an owned fatal annotation or frame, not permission to read runner crash directories or unlock Keychain. A safe scratch-path correction can follow that evidence; a required denied service must be recorded as an isolation blocker. Supported-contract absence still needs server/protocol evidence. No guessed RPC, CLI substitution or app-launch/denial changes were made. Tauri architecture is unchanged. Primary references and exact evidence interpretation are in `scripts/macos/LIVE-PROBE.md`.

Coordinator invocation (new output directory):

```bash
POCKET_MACOS_LIVE_PROBE=1 \
POCKET_MACOS_LIVE_OUTPUT="$PWD/.local/macos-live-probe-crash" \
bash scripts/macos/live-probe.sh
```

Retain only `result.json`, including nonzero exit. Read the corrected `launch.startupOutput.stderr`, then `crash.crashAnnotations` and `crash.backtrace`. Return the fatal message/frame or exact missing-evidence status to this owner. Follower compatibility remains unverified because no authenticated endpoint has been reached.

Validation: **26 Python tests passed**. Added tests cover the source-filename and C++-symbol redaction regressions, minidump identity/time/executable binding, malformed offsets, ignoring unrelated memory streams, annotation redaction, symlink exclusion, private-copy removal, missing dumps and cleanup-failure propagation. Existing actual-subprocess capture, redaction, timeout, environment and denial tests pass. Native guard and Rust are unchanged. Real dump capture and LLDB unwind await macOS CI; synthetic dumps establish parser behavior only. No local tests remain running.

Exact ready files:

- `scripts/macos/live_probe.py`
- `scripts/macos/test_live_probe.py`
- `scripts/macos/LIVE-PROBE.md`
- `apple/macos/IMPLEMENTATION-REPORT.md`

## Previous native singleton startup correction after exit 21

Mac CI 46646222632 at `b14f270` returned `launched_app_exited_before_socket`, natural exit code **21**, no signal, zero stdout bytes and 443 stderr bytes (no truncation or recognized markers). All three Foundation path comparisons were false; GUI visibility inside the sandbox, signature, Gatekeeper, isolation and cleanup passed. Evidence: `.local/apple-ci/macos-live-b14f270/result.json`. Its private stderr was deleted after classification, so the exact message cannot now be recovered.

Chromium defines 21 as `CHROME_RESULT_CODE_PROFILE_IN_USE`; `AcquireProcessSingleton` returns it for both a competing owner and `LOCK_ERROR`. The shipped main executable imports `_ChromeMain`, and its framework contains the singleton-creation and socket-directory failure strings. This narrows the source-supported boundary to native profile/singleton startup, before the follower probe. It does not identify the exact failed syscall or establish another profile owner. The JavaScript/bootstrap markers were absent.

The correction sets **`MAC_CHROMIUM_TMPDIR=<scratch>/tmp`**. Chromium's macOS `GetTempDir` checks this before `NSTemporaryDirectory()`, and singleton creation calls that path through `ScopedTempDir`. The same environment-variable literal exists in the shipped framework at file offset `0xfa07dd7`. The failed socket-directory and singleton-creation strings are at `0xf9e14e1` and `0xea3febe`. The hypothesis is that the previous native temp selection fell outside writable scratch. The override selects an already allowed directory; the Seatbelt profile, executable launch method, signature/peer checks and production adapter remain unchanged. No lock cleanup or sign-in/consent/model action was added.

The previous Foundation booleans tested exact strings only: false does not distinguish `/tmp` aliases, missing environment values or another native default. The checker now reports fixed location classifications, exact environment-match booleans and `issetugid()` before and inside the same sandbox. It opens none of the returned directories and emits no paths. A synthetic native self-test covers expected/alias/other/missing cases. Fixed startup markers now recognize the two native singleton errors; code 21's report meaning preserves both possible source branches. Private capture remains capped at 64 KiB per stream and deleted after classification.

Primary references and exact shipped offsets are recorded in `scripts/macos/LIVE-PROBE.md`. Chromium references are pinned to upstream `21016a2e055da4d21cc0a1031f0513f9c5243244`; this is not claimed as Owl's exact source revision. REA native decompilation was unavailable on Windows, so shipped corroboration is limited to import/string bytes. The prior internal MessagePort route finding remains applicable; no external follower inventory contract was established and no RPC was guessed.

That correction passed 13 Python tests locally and its native checker/self-test subsequently passed CI 46650461713. The natural exit changed to SIGTRAP; see the current diagnostic correction above. These results establish neither a login requirement nor follower compatibility.

## Bounded signed-desktop live probe

Invoke `POCKET_MACOS_LIVE_PROBE=1 bash scripts/macos/live-probe.sh` on a disposable GitHub-hosted macOS runner. `scripts/macos/LIVE-PROBE.md` defines inputs, output, exit codes, isolation, cleanup and the owner/condition for each remaining gate. The coordinator owns workflow dispatch; no shared CI file was edited.

The probe uses the production macOS socket authentication and `Channel::initialize`, pinned to the exact owned child and explicit isolated socket. Signature, publisher, Gatekeeper, version `26.1120.50957` and build `30866` are checked before launch. The app receives empty state, an environment allowlist and a checked Seatbelt boundary excluding existing homes, credentials/account services and outbound IP traffic. Bounded private startup output is redacted into the report and deleted as described above; wire payloads are not reported. Only sanitized `result.json` is retained. The harness stops only its direct child; the runner must then be disposed of. It performs no account/sign-in/consent interaction or model/conversation mutation.

Source finding: an inert scan of all 10,730 packaged JS/MJS/CJS/JSON files in the accepted Mac ASAR found the module 92272 socket helper, but none of Pocket's `thread-owner-discovery`, `thread-stream-following-changed` or `thread-stream-state-changed` literals. Native code and dynamically constructed names remain outside that finding. The attempted REA AST analysis reached its 60-second per-source deadline on the large bootstrap; partial evidence `ev_c38a2ded310e4f0ae9603d3e5786e80358407de2a6f6cc4ab0b032febc202873` is not treated as complete protocol evidence. Direct artifact reads establish the bounded literal/path finding.

No replacement read-only inventory contract was established. The live probe sends only Pocket's actual initialize request and negative client-discovery replies. It reports timeout, disconnect, rejection or malformed response distinctly; even accepted initialize remains `inventory_contract_unverified`, with nonzero acceptance exit 2. It does not manufacture a thread or claim same-conversation compatibility. The macOS owner needs the actual server's read-only inventory/owner contract before extending this probe; an account/UI requirement must be observed by a Mac operator with consent, not inferred from a missing socket.

Earlier local evidence: 11 Windows Rust adapter/probe tests passed (`.local/macos-live-probe-windows.log`); eight original Python harness tests passed. They exercise the exact initialize frame, refusal to take discovery ownership, no follow-up work, timeout without retry, rejection redaction, build pinning, empty environment, source parsing and owned-child cleanup. CI 46642084267 then verified native guard compilation, signature/Gatekeeper and Seatbelt checks, but the app exited before the socket, so kernel peer verification and live initialize did not run. The new diagnostic checks are listed above. No lockfiles or production Windows Pocket/Codex state changed.

Files in the earlier live-probe checkpoint (already integrated):

- `crates/agent/src/native/desktop_ipc.rs`
- `crates/agent/src/native/desktop_macos.rs`
- `crates/agent/src/native/desktop_probe.rs`
- `scripts/macos/live-probe.sh`
- `scripts/macos/live_probe.py`
- `scripts/macos/live_probe_guard.c`
- `scripts/macos/test_live_probe.py`
- `scripts/macos/LIVE-PROBE.md`
- `apple/macos/IMPLEMENTATION-REPORT.md`

## Recovery fixture correction after CI 46633877390

The `9832faa` protocols log (`.local/apple-ci/protocols-9832faa.log`, lines 4714–4757) records six resume-test failures after root/desktop compilation, native tests, and frontend/browser tests. The runtime result was 162 passed, 6 failed, 1 ignored. All six failures came from the same fixture mismatch: `resume_verified_with` calls `verify_ready_plan`, then `generation`, then the real `installation::generation` filesystem read. On macOS that read requires `runtime-manifest.json`, but `resume_fixture` wrote only `windows-manifest.json`. It failed before reaching readiness or resume RPCs; the lost-reply test therefore received ENOENT instead of its injected `resume reply lost`.

`desktop/runtime/src/native_update_recovery_tests.rs` now writes and corrupts the manifest selected by `platform::MANIFEST`, and uses `platform::file` for synthetic executable names. The eight rejection cases assert their exact expected errors, including `native_generation_changed` for the corrupted manifest. This prevents a missing fixture file from falsely satisfying the readiness, ownership, inventory, or manifest rejection tests. Production recovery code, durable publication, rollback, and no-replay assertions are unchanged; no tests were skipped or disabled.

Validation on Windows:

```powershell
$env:CARGO_TARGET_DIR='E:\cp-build\apple-port-macos'
$env:CARGO_PROFILE_DEV_DEBUG='0'
$env:CARGO_PROFILE_TEST_DEBUG='0'
$env:CARGO_INCREMENTAL='0'
cargo test --locked --manifest-path desktop/Cargo.toml -p pocket-desktop-runtime --lib native_update::
```

Result: **30 passed, 0 failed, 8 existing opt-in tests ignored**, including all six reported resume cases. Log: `.local/macos-native-recovery-windows.log`. No test process remains running. No dependency or lockfile changes were needed.

Files in the recovery correction subsequently integrated in `b957b0a`:

- `desktop/runtime/src/native_update_recovery_tests.rs`
- `apple/macos/IMPLEMENTATION-REPORT.md`

The existing `bash scripts/macos/check.sh` includes these runtime library tests. CI 46636140065 at `7a4db06` preceded this correction. This owner did not change CI scripts, workflows, signing requirements, or another owner's files.

## Earlier implementation integration state (`66254cf`)

- Root and desktop lockfiles are stable: both `cargo metadata --locked --no-deps --format-version 1` commands passed during this continuation. No dependencies were added afterward. Root lock has four added lines; desktop has 29. Standalone runtime-host and runtime-ipc locks also include the core macOS dependencies. The standalone Apple-client lock remains coordinator-owned.
- No build or test started by this owner remains running at handoff. Commands use `E:\cp-build\apple-port-macos` with `CARGO_PROFILE_DEV_DEBUG=0`, `CARGO_PROFILE_TEST_DEBUG=0`, and `CARGO_INCREMENTAL=0`; Cargo jobs were serialized.
- Broker hello gates include macOS for `runtime.ensure.cli`; `runtime.desktop.unavailable` excludes macOS. Until a live authenticated desktop follower is initialized with a verified inventory, hello includes `runtime.desktop.protocol_unverified`. Desktop remains the default session source, with no automatic CLI substitution. Changes are limited to the platform capability section and platform callers; coordinator-owned push changes are retained.

## Implemented source

### Native adapters and credentials

- `crates/core/src/native_process_macos.rs`: libproc process birth identities in microseconds; executable lookup with same-user and birth-identity rechecks; zombie/ESRCH termination handling; Unix-socket authentication using `getpeereid` and `LOCAL_PEERPID`; bounded same-user open-file inventory using native FD/inode information. Query denial is uncertainty, not evidence that an owner exited.
- `crates/core/src/macos.rs`: account home from `getpwuid_r`, persistent Application Support paths, signed Codex bundle discovery pinned to compile-time `POCKET_CODEX_TEAM_ID`, and generic-password Keychain storage for pairing bootstrap tokens. Config files hold bound Keychain references. Private capability reads use `O_NOFOLLOW`, current UID, and private permissions.
- Admission/storage adapters create private macOS state directories, check physical paths and file identities, and use private lock files. Runtime IPC reads use the macOS private-file check.
- CLI discovery includes native bundle resources and standard Homebrew locations. Unix CLI socket connections authenticate their peer before protocol traffic. Network discovery uses `getifaddrs` and SystemConfiguration/CoreFoundation for interface identity, hardware classification, and the primary IPv4 interface.
- Agent native-host/process discovery, rollout owner queries, desktop catalog/control/history/session callers, and managed-runtime platform selection include macOS. Bridge installed-admission names and manifests use native filenames; process identity and runtime registry paths are ported.

### Same desktop conversation

`crates/agent/src/native/desktop_macos.rs` discovers the source-observed current and legacy endpoints. `CODEX_HOME` takes precedence over the account home plus `.codex`; current IPC is `home/ipc/ipc.sock`. Over the macOS 103-byte limit, it checks the existing `/tmp/codex-ipc-UID/<sha256(realpath(home/ipc))>/ipc.sock` alias and its exact symlink target. Discovery does not create or change the official app directories. An explicit absolute `POCKET_CODEX_IPC_SOCKET` remains exclusive, with no fallback. Missing/stale candidates can fall through to the legacy endpoint; an authentication failure cannot. It verifies socket ownership, kernel peer UID/PID/birth identity, and the process image against the signed Codex bundle before reusing the existing follower protocol. The existing initialize, owner-discovery, snapshot revision, rollout/profile binding, and write checks remain in the shared implementation. The peer identity is rechecked after bundle verification.

The official downloaded macOS artifact now supplies static evidence: `ChatGPT.app`, `com.openai.codex`, version `26.1120.50957` (build `30866`), CodeDirectory Team ID `2DC432GLL2`, native CLI at `Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex`. Its bootstrap confirms the endpoint algorithm and CLI resolver. `CODEX-DESKTOP-EVIDENCE.json` records this evidence. Production still requires compile-time publisher pinning and runtime Apple signature verification; the observed CodeDirectory is not a substitute for verifying its signature chain. Live owner discovery and follower compatibility remain untested. Failed connection/authentication/version/profile validation retains the explicit protocol-unverified result. No automatic override is installed into the Codex app.

### Desktop and lifecycle

- Existing Tauri/React management UI is retained with menu-bar/Accessory activation, native Codex opening, macOS firewall settings, and distinct Sparkle update controls. Windows optional repair integrations are omitted on macOS. Initial preparation errors are retained in dashboard diagnostics; background login launch requests the persistent supervisor.
- Pairing and connectivity credentials use Keychain. SSH passwords/passphrases remain ephemeral; relay export resolves pairing references on the execution device and exports hashes, not token values.
- `apple/macos/Login/main.swift` registers/unregisters/reads an `SMAppService` launch agent. The `requiresApproval` result is retained as `requires_approval`, leaves startup off, and offers the public `SMAppService.openSystemSettingsLoginItems()` API. Opening settings does not claim approval; explicit fresh readback is required. The short-lived login helper opens the manager in the background. Its launchd plist has no keep-alive runtime ownership.
- Velopack `manager_update` and every caller are Windows-only, fixing macOS CI calls into Windows-only `create_config_from_root_dir`. macOS commands and its supervisor continue through Sparkle and `macos::advance_update`; no success stubs were introduced.
- `apple/macos/SparkleBridge.m` loads the embedded Sparkle framework and uses its public updater controller on the main thread. Feed and Ed25519 public key are required. Unsigned development builds report updater unavailable.
- Signed app payloads stage into immutable `~/Library/Application Support/CodexPocket/bin/<manifest digest>` generations. Mutable state and journals stay outside the replaceable app. A stable native launcher selects the recorded generation; native bridge admission verifies its recorded identity and the immutable manifest.
- Live updates use the existing authenticated checkpoint/release/verification protocol. They do not kill native Codex processes or Runtime Hosts. Rollback binds the prior pointer to the installation and state directory. Cold publication holds the root supervisor, state supervisor, and agent locks. A cold-start journal is confirmed by authenticated helper generation plus process identity.
- Unsupported handoff restores the old pointer and waits for all three owner locks to become available. Unresolved journals block a later release from silently replacing the operation. Failed/uncertain handoffs remain diagnostic recovery gates; there is no completed macOS user recovery workflow yet.

## Script interfaces for the coordinator

### `bash scripts/macos/check.sh`

Requires macOS and Xcode command-line tools. Uses caller `CARGO_TARGET_DIR` or `.local/apple-target`; sets deployment target 14.0 and bounded debug/cache settings.

1. Installs Rust's `aarch64-apple-darwin` standard target and explicitly checks root workspace/tests, runtime-host bins/tests, and desktop workspace/tests for Apple Silicon, including when `uname -m` is `x86_64`.
2. Runs native-host-architecture root checks, core/CLI/network tests, runtime-ipc tests, builds runtime-host bins and sets `MANAGED_RUNTIME_TEST_HOST`.
3. Runs targeted agent native, native-host admission, session access, desktop-control, managed-discovery, and broker push tests; bridge library tests.
4. Installs locked Node packages, runs frontend tests/build, desktop workspace check, and desktop runtime library tests.
5. Compiles both Swift helpers for the runner architecture and arm64, validates the launch-agent plist, and runs Python packaging tests.

The existing end-to-end native-host fixture module is still Windows-gated. Building its fixture executable in this script does not establish that the full live Host suite executes on macOS. The enabled native-host admission test uses isolated protocol peers. Further native lifecycle evidence remains required.

### `bash scripts/macos/package.sh`

Requires an Apple Silicon Mac and these environment inputs:

| Variable | Required value |
| --- | --- |
| `POCKET_SIGN_IDENTITY` | Developer ID Application signing identity |
| `POCKET_TEAM_ID` | Pocket publisher Team ID, compiled into runtime verification |
| `POCKET_CODEX_TEAM_ID` | Independently verified Codex publisher Team ID |
| `POCKET_NOTARY_PROFILE` | Existing notarytool Keychain profile |
| `POCKET_SPARKLE_DIR` | Explicit official Sparkle distribution with framework and `bin/generate_appcast` |
| `POCKET_SPARKLE_PUBLIC_KEY` | Sparkle Ed25519 public key |
| `POCKET_UPDATE_BASE_URL` | HTTPS release directory |

Optional: `POCKET_MACOS_OUTPUT` (must not already exist), `POCKET_BUILD_ID`, `POCKET_BUNDLE_BUILD`, `OPENSSL_DIR`, and an explicit `POCKET_CLOUDFLARED` plus `POCKET_CLOUDFLARED_SHA256`. OpenSSL static archives are required; the default location is `brew --prefix openssl@3`. The script does not install signing identities or retrieve private keys.

Builds pinned native P2P and its CTest fixture, Rust payloads and frontend, Swift helpers, Pocket icon assets, and the app bundle. Ships `native/p2p/licenses/*.txt` under `Contents/Resources/licenses` in addition to the dependency inventory. Rewrites native library install names, signs inside-out, creates the signed-payload manifest, notarizes/staples the app and DMG, and generates the Sparkle appcast using a Keychain signing key.

Output defaults to `.local/macos-release/<version>`, with the app, DMG, and `feed/appcast.xml`. **This package script has not run on macOS.** The dependency audit checks architecture and rejects absolute build-machine library paths; it does not yet fully resolve every relative `@rpath` reference. Nested Sparkle signing/entitlements and actual library loading must be validated before release.

### `POCKET_MACOS_ACCEPTANCE=1 bash scripts/macos/acceptance.sh`

Read-only installed-app checks: signature, Gatekeeper, staple, login registration status, and authenticated helper generation. Optional `POCKET_MACOS_APP` selects the app (default `/Applications/Codex Pocket.app`). This does not enable login registration or exercise a desktop conversation/update.

Opt-in Keychain fixture:

```sh
cargo test --locked -p pocket-core --lib macos::tests::keychain_pairing_roundtrip_and_reference_binding -- --ignored --exact
```

Requires an unlocked login Keychain. It uses UUID-scoped fixture accounts and removes those accounts on exit. Default tests do not execute this fixture.

## Evidence at the second checkpoint

| Check | Result and scope |
| --- | --- |
| CI 46626148950 (`44acab4`) | Agent test-target compile failed on Windows-only assistant fixture and private cross-crate helper. Both fixes landed in coordinator commit `66254cf` |
| CI 46628289145 (`66254cf`) | Root Apple Silicon workspace/test-target check and runtime-host check passed. Desktop compile failed on Velopack Windows-only locator; this checkpoint gates its module and callers. Native wire/P2P stages passed; full macOS test stage has not completed |
| `cargo test --locked -p pocket-core --lib` | 19 passed, including three endpoint tests: current/legacy precedence, UTF-8 103-byte boundary and independently computed alias digest, and explicit override refusal. Log `.local/macos-discovery-green.log` |
| `cargo check --locked --target aarch64-apple-darwin -p pocket-core --tests` | Passed after observed bundle/CLI path changes; type-check only. Log `.local/macos-discovery-crosscheck.log` |
| `cargo check --locked -p pocket-agent --tests` | Windows passed after automatic endpoint integration. Log `.local/macos-agent-win-check.log` |
| `cargo test --locked --manifest-path desktop/Cargo.toml -p pocket-desktop-runtime --lib` | Windows: 231 passed, 0 failed, 19 ignored after Velopack boundary changes. Log `.local/macos-runtime-regression.log` |
| `cargo check --locked --manifest-path desktop/Cargo.toml --workspace --tests` | Windows passed after final Rust changes. Log `.local/macos-desktop-regression.log` |
| Desktop command tests | Eight existing startup tests and one dedicated approval state/expiry/invalid-readback test passed. Logs `.local/macos-login-rust.log`, `.local/macos-login-approval.log` |
| `npm test` | 310 passed, 12 files. Log `.local/macos-final-frontend.log` |
| `npm run build` | Passed, including TypeScript; rebuilt by final browser test. Log `.local/macos-login-build.log` |
| `npx playwright test macos-startup.spec.ts` | One passed: settings opening, no premature startup success, explicit readback, Sparkle panel. Browser render inspected on Windows with macOS command fixtures; no native macOS UI claim. Screenshots under `.local/v06-desktop-ui/macos-startup-macOS-approv-fc841-fresh-registration-evidence/` |
| `bash -n apple/macos/inspect-codex.sh`; JSON parsing; scoped `git diff --check` | Passed |
| Locked dependency state | Root and desktop locks unchanged in this second checkpoint |

No build/test remains running. No native macOS APIs were executed locally. Shell/Python package tests and signed installation/update acceptance remain open. The downloaded official DMG and static extraction are ignored local evidence under `.local/apple-desktop-probe`, not release artifacts or committed sources.

### Official-artifact inspection for the coordinator

Run `bash apple/macos/inspect-codex.sh` on macOS. It downloads the exact official HTTPS endpoint (or reads `POCKET_CODEX_DMG`), mounts read-only without opening the app, validates the Apple signature requirement and Gatekeeper assessment, records Info.plist and CLI code-signing details, then detaches. `POCKET_CODEX_PROBE_OUTPUT` must name an absent output directory. Default output is `.local/codex-macos-probe`. The script contains the statically observed Team ID and bundle identifier; success verifies them through Apple's tooling. It does not launch or install Codex. The coordinator subsequently corrected the inline `codesign -R` requirement prefix and recorded successful Apple signature and Gatekeeper checks on macOS arm64 in CI 46633877390 at `9832faa`; see `CODEX-DESKTOP-EVIDENCE.json`. Live follower validation remains pending.

### Exact files for the earlier implementation checkpoint

`CHECKPOINT-FILES.txt` retains the earlier implementation checkpoint's paths, now committed by the coordinator. For the current launch diagnostics, use the four ready files listed at the start of this report. No staging, commit, or push was performed by this owner.

## Remaining gates and ownership

1. **Coordinator:** dispatch the bounded opt-in live probe on a disposable macOS runner and retain its sanitized `result.json` on nonzero exit. The normal `scripts/macos/check.sh` continues to cover the recovery correction integrated in `b957b0a`; return native failures to this owner.
2. **macOS owner after CI:** repair the next native compile/test failures and complete/update this evidence record. Windows regression and browser approval guidance have passed at this checkpoint; Swift execution and actual system approval still require macOS.
3. **Mac with installed Codex:** artifact publisher/path verification passed in CI 46633877390; validate the private protocol against a running app. Verify owner discovery, same-thread history, send, interrupt, approvals, and reconnect without CLI substitution or uncertain-write replay.
4. **Signed installation:** verify Keychain access by the agent/manager across upgrades, login approval/disable/readback, App Translocation and Application Support paths, actual networking/LAN permission/firewall behavior, and native P2P library loading.
5. **Release/update acceptance:** execute packaging with authorized credentials, independently verify appcast/DMG trust, then exercise app replacement during a busy Codex desktop turn and busy Runtime Host. Record PID/birth identities, active operations, journals, successful and failed candidate handshakes, rollback, crash/relaunch, and absence of replay. Immutable old generations are intentionally retained; collection is not implemented.
6. **Independent review:** inspect native FFI layouts, socket identity checks, immutable staging/launcher binding, Keychain boundaries, and lifecycle recovery before claiming macOS parity or distributing a release.

## Primary implementation references

Consulted Apple XNU `bsd/sys/un.h` and `bsd/sys/proc_info.h` (Apple's `apple-oss-distributions/xnu` source), the installed Rust libc Apple bindings, Apple ServiceManagement `SMAppService` documentation, and Sparkle's public `SPUUpdaterDelegate.h`/updater-controller API. Sparkle postponement callbacks do not cover every installation-at-quit path; this is why active runtime generations live outside the manager app rather than relying on a postpone callback to protect busy hosts.

The second checkpoint also consulted the official `https://openai.com/codex/` download link, the downloaded Mac DMG Info.plist/Mach-O CodeDirectory/ASAR modules 34338, 92272 and 29805, and Apple's documentation JSON for `SMAppService.openSystemSettingsLoginItems()`. Raw extracted third-party code is not committed.
