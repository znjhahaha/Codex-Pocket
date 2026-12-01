# Apple port implementation

Baseline: `c2dc37a`; accepted 2026-12-01. Owner: current Codex task.

## Contract

- iPhone: native SwiftUI/UIKit, Pocket visual identity and key motion, complete remote Android functionality; no on-phone Codex execution.
- macOS: existing Tauri/React UI and Rust business logic, Apple Silicon, direct signed/notarized distribution. Same native desktop conversation, not a substituted CLI conversation.
- iOS 18+, macOS 14+. iPhone distribution through TestFlight then App Store.
- Credentials stay on the execution device; pairing/SSH secrets in Keychain; uncertain writes are never automatically replayed. Existing Android and Windows behavior remains compatible.
- At most two subagents running at once, including reviewers. No subagent may spawn descendants.
- No Mac/iPhone is available locally. Apple compile/simulator checks belong in macOS CI; real desktop ownership, push, gestures, signing and App Store acceptance remain explicit device/account gates.

## Work and ownership

1. Coordinator: `crates/apple-client`, `apple/Transport`, `scripts/apple`, `.github/workflows/apple.yml`, shared contracts and acceptance matrix; real TLS transport, requests, chunk reassembly, event stream, Swift bindings and build integration. Also APNs gateway/provider registration in `deploy/push` and `crates/agent/src/push.rs` plus exact broker push call sites.
2. iPhone owner: `apple/ios`, `apple/Packages/PocketCore`, `apple/project.yml`, associated tests and iPhone resources. Native screens, persistent state, media, pairing, navigation, approval, assistant, Stash, extensions. Read Android callers for exact payload semantics. Consume the transport contract below.
3. macOS owner: desktop and native Rust macOS adapters, `apple/macos`, `scripts/macos`; no edits to push files or coordinator-owned build/workflow files. Complete callers and recovery, retain running host lifecycle on upgrade. Write platform evidence tests.
4. Coordinator integrates, runs targeted Rust/Node/Swift checks, obtains an independent review with available agent slot, fixes findings with original owner, and records exact remaining acceptance dependencies.

## Shared transport contract (fixed for integration)

Generated Swift module: `PocketWire` from UniFFI crate `pocket-apple-client` / Rust lib `pocket_apple_client`.

`PocketClient()` constructs a disconnected client. Methods are synchronous blocking Rust calls; call off MainActor (Swift detached task), never block the UI. One client per connection generation.

```swift
try client.connect(configJson: String) // JSON ConnectionConfig from Android Models.kt; returns Void
try client.request(method: String, paramsJson: String, commandId: String?, timeoutMs: UInt32) -> String // result JSON only
try client.nextEvent(timeoutMs: UInt32) -> String? // notification JSON; nil = timeout
client.disconnect()
client.activeRouteKind() -> String? // lan, relay, cloudflare, ssh, p2p; nil after disconnect
```

`PocketWireError`: `InvalidInput(code: String)`, `Transport(code: String)`, `Protocol(code: String)`, `Rejected(code: String)`, `Uncertain(commandId: String)`. Error strings contain safe fixed codes only. `Uncertain` preserves journal, never sends again automatically. Constructor does no network. connect validates configured routes and inner certificate pin; callers then perform `pair` or `hello` exactly as Android. Configuration never includes a model API key. Any adapter change must update this contract and its consumer in the same integration.

`configJson`: `relayUrl`, `room`, `phoneToken`, `certificateSha256`, optional `routes`, `computerId`, `policy` (`automatic`, `lan`, `public`). Route and pairing formats are existing wire v1. iOS keeps QR metadata and returned device token separately in Keychain.

P2P: `p2pAvailable()` checks the adapter; `connectP2p(configJson:signaling:credentialsJson:generation:useStun:)` negotiates over an authenticated existing `PocketClient`, applies the same pin and hello, and returns the new hello result. Keep the old connection until this succeeds. The native static adapter is part of the iOS XCFramework.

iPhone automatically attempts direct negotiation only from an authenticated public route advertising `p2p.v1`, respecting the LAN-only policy and user preference. Candidate admission checks hello and synchronization before switching. The old route retires after its outstanding requests finish; uncertain writes are never replayed. Polling survives a deliberate route switch. Real device network changes remain an acceptance scenario.

SSH: `probeSshHost(host:port:)` obtains a SHA256 fingerprint without authenticating. Confirm the identity before `inspectSshHost(targetJson:)` or `prepareSshHost(targetJson:bundleDirectory:)`. Target JSON is `{version:1,host,port,username,hostKey,authentication,backendPort}`; authentication is `{kind:"password",value}` or `{kind:"private_key",pem,passphrase}`. `inspectSshHost` returns `{architecture,home}`. Preparation verifies the pinned signed Linux bundle before upload and returns the pairing JSON. Save the actual loopback port from this pairing, since an existing healthy host retains its own port. Add `ssh: target` to connection config to carry the pinned TLS stream over SSH.

APNs: hello capability `push.apns.v1` identifies compatible helpers. Query `push/status` before registration. `push/register` adds `provider:"apns"` and `environment:"sandbox"|"production"`; legacy Huawei registrations stay unchanged. Device/provider identifiers and secrets stay out of diagnostic messages.

Signed Linux resources are staged from `apple/RuntimeBundles/linux-runtime.zip` by the build. Its existing RC47 bundles allow installation development; the release archive script requires newly signed bundles matching the release version. Existing healthy remote hosts are reused without downgrade.

## Verification

- Transport: real loopback TLS handshake and pin rejection, frame boundaries, ordered/rejected chunks, peer disconnect before/after mutation, cancellation/timeout and late reply, event backpressure, route validation, token redaction.
- Push: legacy Huawei registration, APNs token/environment validation, HTTP/2 JWT requests, token rotation, retry/outcome semantics, secret redaction.
- Apple: deterministic state/model tests and UI launch on simulator; signed release/device acceptance distinguished from source tests. Build scripts must not silently substitute stubs for missing native libraries.
- Compatibility: targeted existing Rust and Node tests; Swift payloads checked against actual Android implementations. Do not run broad Android tests unless Android is changed.

## Acceptance record

Track completion and failures in `apple/ACCEPTANCE.md`; leave unsupported or untested items explicit. A scaffold or passing unit test alone does not establish parity.

## Current coordinator evidence (2026-12-01)

- Rust Apple client: 8 unit tests and 8 TLS wire integration tests passed on Windows. Separate explicit native DataChannel fixture passed negotiation, pinned TLS, hello and ping after the old signaling route closes.
- SSH lifecycle: pairing preserves the installed generation, including transient failed health reads, and can recover that same stopped generation. Four actual-shell fixtures passed. Pairing no longer attempts an upgrade or rollback; host upgrades need their own explicit release operation. Live SSH host/network and Apple libssh2 remain untested.
- Signed resource staging: 7 Python tests passed, including bad key/hash/path and stale release version rejection; both existing signed architectures staged successfully.
- Push: 17 Node tests, 2 integrated broker registration tests and 7 Rust provider tests passed.
- Swift bindings regenerated for SSH and P2P. Native device and simulator XCFramework compilation passed at `66254cf`; Xcode reached app compilation but failed on a host Homebrew SQLite library selected for the simulator. `355b749` switches Apple destinations to SDK SQLite. Simulator, physical device and signing acceptance remain pending.

## CI and independent review

- Branch pushed with authorization: `codex/apple-port`, checkpoint `f92b858`, compatibility correction `44acab4`.
- First Apple CI (`46624975284`): Swift core compiled; one incorrect tag test expectation and linked macOS fixture path failed. The expectation was aligned with the existing Android literal boundary rule and fixture paths were corrected without changing storage security.
- Second Apple CI (`46626148950`): all 19 Swift core tests and native wire/P2P checks passed. macOS test compilation exposed two cfg/visibility defects; iOS static CMake export exposed an omitted MbedTLS export set. Fixes are in the next checkpoint.
- Windows CI on `44acab4` passed. Android's unchanged `createRenameAndFirstSendKeepNativeIdentity` passed on `f92b858`, then expected 3 native writes but observed 2 on `44acab4`; the original scope has no Android source edits. Keep this intermittent failure visible until a later candidate passes.
- Independent review found and reproduced blocked `commands/status` selectors and unintended SSH downgrade after one failed health read. Both have regression tests; receipt selectors now remain reads and pairing never switches an installed generation.
- `355b749` is pushed; Windows and Android CI passed (run `46631422767`). Apple run `46631422901` covers recovery tests, Pocket vector assets, Markdown/table rendering, tutorial scenes, simulator screenshots and native Mac discovery/login fixes.
- The Mac artifact inspection on `355b749` downloaded and mounted the official DMG and displayed its publisher/metadata. Signature verification rejected the `codesign -R` argument as a filename; inline requirements need an `=` prefix. Both runtime verification call sites and the inspection script are corrected together in the next checkpoint. This is not yet successful signature validation.
