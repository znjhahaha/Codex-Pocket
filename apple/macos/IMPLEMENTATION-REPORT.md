# macOS implementation checkpoint

Date: 2026-12-01. Shared worktree: `C:\Users\82206\.codex\worktrees\apple-port\codex2`.

This is the source checkpoint requested for the coordinator's first real macOS CI run. Implementation and validation are incomplete. No Mac, Apple signing account, or live macOS Codex desktop was available to this owner. The coordinator owns committing/pushing `codex/apple-port`, CI, and independent review. This owner created no descendants and made no commits or pushes.

## Integration state

- Root and desktop lockfiles are stable: both `cargo metadata --locked --no-deps --format-version 1` commands passed during this continuation. No dependencies were added afterward. Root lock has four added lines; desktop has 29. Standalone runtime-host and runtime-ipc locks also include the core macOS dependencies. The standalone Apple-client lock remains coordinator-owned.
- No build or test started by this owner remains running at handoff. Commands use `E:\cp-build\apple-port-macos` with `CARGO_PROFILE_DEV_DEBUG=0`, `CARGO_PROFILE_TEST_DEBUG=0`, and `CARGO_INCREMENTAL=0`; Cargo jobs were serialized.
- Broker hello gates include macOS for `runtime.ensure.cli`; `runtime.desktop.unavailable` excludes macOS. An unset desktop socket adds `runtime.desktop.protocol_unverified`. Desktop remains the default session source, with no automatic CLI substitution. Changes are limited to the platform capability section and platform callers; coordinator-owned push changes are retained.

## Implemented source

### Native adapters and credentials

- `crates/core/src/native_process_macos.rs`: libproc process birth identities in microseconds; executable lookup with same-user and birth-identity rechecks; zombie/ESRCH termination handling; Unix-socket authentication using `getpeereid` and `LOCAL_PEERPID`; bounded same-user open-file inventory using native FD/inode information. Query denial is uncertainty, not evidence that an owner exited.
- `crates/core/src/macos.rs`: account home from `getpwuid_r`, persistent Application Support paths, signed Codex bundle discovery pinned to compile-time `POCKET_CODEX_TEAM_ID`, and generic-password Keychain storage for pairing bootstrap tokens. Config files hold bound Keychain references. Private capability reads use `O_NOFOLLOW`, current UID, and private permissions.
- Admission/storage adapters create private macOS state directories, check physical paths and file identities, and use private lock files. Runtime IPC reads use the macOS private-file check.
- CLI discovery includes native bundle resources and standard Homebrew locations. Unix CLI socket connections authenticate their peer before protocol traffic. Network discovery uses `getifaddrs` and SystemConfiguration/CoreFoundation for interface identity, hardware classification, and the primary IPv4 interface.
- Agent native-host/process discovery, rollout owner queries, desktop catalog/control/history/session callers, and managed-runtime platform selection include macOS. Bridge installed-admission names and manifests use native filenames; process identity and runtime registry paths are ported.

### Same desktop conversation

`crates/agent/src/native/desktop_macos.rs` connects only to an explicitly supplied absolute `POCKET_CODEX_IPC_SOCKET`. It verifies socket ownership, kernel peer UID/PID/birth identity, and the process image against the signed Codex bundle before reusing the existing follower protocol. The existing initialize, owner-discovery, snapshot revision, rollout/profile binding, and write checks remain in the shared implementation. The peer identity is rechecked after bundle verification.

The private macOS endpoint, supported Codex versions, exact bundle layout, and follower protocol have **not** been observed on a Mac. Without the endpoint/publisher configuration the feature fails closed with a macOS protocol/publisher diagnostic. A configured socket is not proof of feature parity. No automatic override is installed into the Codex app.

### Desktop and lifecycle

- Existing Tauri/React management UI is retained with menu-bar/Accessory activation, native Codex opening, macOS firewall settings, and distinct Sparkle update controls. Windows optional repair integrations are omitted on macOS. Initial preparation errors are retained in dashboard diagnostics; background login launch requests the persistent supervisor.
- Pairing and connectivity credentials use Keychain. SSH passwords/passphrases remain ephemeral; relay export resolves pairing references on the execution device and exports hashes, not token values.
- `apple/macos/Login/main.swift` registers/unregisters/reads an `SMAppService` launch agent. The short-lived login helper opens the manager in the background. Its launchd plist has no keep-alive runtime ownership.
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

## Evidence at this checkpoint

| Check | Result and scope |
| --- | --- |
| Root + desktop locked metadata | Passed during this continuation; no later dependency changes |
| `cargo check --locked --target aarch64-apple-darwin -p pocket-core -p pocket-network -p codex-cli-adapter --tests` | Passed on Windows after native/Keychain test additions; type-check only, no Apple API execution. Log: `.local/macos-native-crosscheck.log` |
| Full agent/bridge Darwin cross-check | Blocked in native dependency compilation: Windows `cc` rejects `-arch arm64` and `-mmacosx-version-min`; `rquickjs-sys` requires the Apple toolchain/SDK. Agent/macOS desktop bodies have not been fully type-checked here. Log: `.local/macos-agent-crosscheck.log` |
| Earlier Windows core/network/CLI library tests | 16 core and 4 network passed; CLI library had zero unit tests. Later storage/test edits were not rerun |
| Earlier Windows agent library check | Passed before final caller changes |
| Earlier Windows desktop runtime library tests | 228 passed, 0 failed, 19 ignored. Final launcher/update/SSH changes and newly added tests were made afterward and are not covered by that result |
| Earlier Windows Tauri desktop binary check | Passed before final startup/diagnostic changes |
| Frontend tests | Attempt failed before execution because `vitest` was absent. `npm ci --no-audit --no-fund` then succeeded (111 packages); tests/build were not rerun before the requested freeze. Logs: `.local/macos-frontend-tests.log`, `.local/macos-npm-ci.log` |
| Added tests awaiting execution | Sparkle UI states, update-journal retention and rollback-pointer binding, SSH hash-only projection, packaging inventory failures, macOS native process/socket/inode tests, opt-in Keychain test |
| Swift/ObjC, native macOS tests, UI rendering/interactions, shell/Python packaging tests | Not executed at this checkpoint |

Earlier Windows results were retained from the pre-interruption work and apply to their earlier candidates only. The final edited candidate needs Windows regression after CI repairs. Coordinator-reported broker push/P2P results are separate from this owner's verification.

## Remaining gates and ownership

1. **Coordinator:** commit the shared checkpoint and run `scripts/macos/check.sh` in real macOS CI. Return compiler/test failures to this owner. First macOS execution may expose additional cfg callers or platform-dependent fixtures.
2. **macOS owner after CI:** repair the scoped failures, run final Windows regression serially on the assigned target, run frontend render/interaction checks, and complete/update this evidence record. Current macOS login `requiresApproval` is emitted by Swift but still reaches a generic startup readback error in the management command; user-directed System Settings guidance remains unfinished.
3. **Mac with installed Codex:** establish publisher identity, executable/CLI resource paths, and the actual private endpoint/protocol. Verify owner discovery, same-thread history, send, interrupt, approvals, and reconnect without CLI substitution or uncertain-write replay.
4. **Signed installation:** verify Keychain access by the agent/manager across upgrades, login approval/disable/readback, App Translocation and Application Support paths, actual networking/LAN permission/firewall behavior, and native P2P library loading.
5. **Release/update acceptance:** execute packaging with authorized credentials, independently verify appcast/DMG trust, then exercise app replacement during a busy Codex desktop turn and busy Runtime Host. Record PID/birth identities, active operations, journals, successful and failed candidate handshakes, rollback, crash/relaunch, and absence of replay. Immutable old generations are intentionally retained; collection is not implemented.
6. **Independent review:** inspect native FFI layouts, socket identity checks, immutable staging/launcher binding, Keychain boundaries, and lifecycle recovery before claiming macOS parity or distributing a release.

## Primary implementation references

Consulted Apple XNU `bsd/sys/un.h` and `bsd/sys/proc_info.h` (Apple's `apple-oss-distributions/xnu` source), the installed Rust libc Apple bindings, Apple ServiceManagement `SMAppService` documentation, and Sparkle's public `SPUUpdaterDelegate.h`/updater-controller API. Sparkle postponement callbacks do not cover every installation-at-quit path; this is why active runtime generations live outside the manager app rather than relying on a postpone callback to protect busy hosts.
