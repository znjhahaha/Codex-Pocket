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

- Rust Apple client: 8 unit and 9 TLS wire integration tests passed. The separate native DataChannel fixture passed negotiation, pinned TLS, hello and requests after the old signaling route closes. `3777e75` exposes the actual active route and adds automatic migration/request retirement; its Mac tests passed and linked iPhone checks are pending.
- SSH pairing preserves an installed generation, including transient failed health reads, and can restart that same stopped generation. Four shell lifecycle fixtures passed. Signed resource staging passed seven Python tests; the packaged RC47 bundle remains a development input and the release-version gate stays in force.
- Push: 18 Node tests passed after adding exact pairing-device routing for event notifications; existing Huawei registration remains compatible. Real APNs deployment/delivery is pending.
- Mac CI passed the backend/native/runtime checks, 310 frontend tests, the browser login/update scenario, 168 runtime tests and native login helper compilation. Official app signature/Gatekeeper passed for version 26.1120.50957 build 30866. The first live app probe exited before its socket; the diagnostic correction observed exit 21 with native path checks false; that boundary is being investigated. Same-desktop-thread support is still unverified.
- iPhone device/simulator native libraries, app and extensions built. At `e4a0b82`, 79 core and 11 app tests passed; eight of nine UI cases passed. The failing child-reader case stopped at the conversation menu. At `f1864c9`, 86 core/11 app tests and all nine original UI cases passed. Three added Stash tests exposed menu/cursor-setup failures; their corrections await the next run.
- Actual simulator and Mac browser fixture screenshots were inspected. Markdown scroll-dismissal, composer placeholder and tutorial contrast were corrected. Full animation/accessibility and installed-device acceptance remain open.
- Independent recovery review identified and corrected desktop metadata-only history, stale native provenance, draft publication races and push-origin ambiguity. An independent attachment review found an import could be lost while restoration was unfinished. Atomic scoped import persistence and a regression case address that finding; seven core and three app recovery cases await Apple CI.

Exact candidate/run evidence, ongoing owners and all remaining feature/release gaps are maintained in `ACCEPTANCE.md` and the platform implementation reports. A pending job, fixture render or source checkpoint is not full parity or a published build.
