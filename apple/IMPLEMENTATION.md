# Apple port implementation

Baseline: `c2dc37a`; accepted 2026-12-01. Owner: current Codex task.

## Contract

- iPhone: native SwiftUI/UIKit and complete remote Android functionality; no on-phone Codex execution. The December 1 follow-up chooses Apple-native navigation, controls and Liquid Glass while retaining Pocket branding/content, replacing the earlier aim to reproduce Android control styling/motion. Functional parity remains required.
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

- Rust Apple client: 8 unit and 9 TLS wire integration tests passed. The separate native DataChannel fixture passed negotiation, pinned TLS, hello and requests after the old signaling route closes. Automatic migration/request retirement passed Mac and Swift policy tests; real device route changes remain open.
- SSH pairing preserves an installed generation, including transient failed health reads, and can restart that same stopped generation. Four shell lifecycle fixtures passed. Signed resource staging passed seven Python tests; the packaged RC47 bundle remains a development input and the release-version gate stays in force.
- Push: 18 Node tests passed after adding exact pairing-device routing for event notifications; existing Huawei registration remains compatible. Real APNs deployment/delivery is pending.
- Mac CI passed the backend/native/runtime checks, 310 frontend tests, the browser login/update scenario, 168 runtime tests and native login helper compilation. Official app signature/Gatekeeper passed for version 26.1120.50957 build 30866. The live probe now reaches a SIGTRAP before socket initialization; sanitized startup warnings are retained for diagnosis. Same-desktop-thread support is still unverified.
- At `01decb6` (`46651026734`), iPhone device/simulator libraries, app and extensions built; 112 core, 17 app and 14 UI tests passed. This covers Assistant task draft navigation, Stash cursor/editing corrections and attachment-only notes. Chat/child tab visibility and retained task-draft screenshots were inspected. Subsequent reading-anchor and Liquid Glass changes await their own iOS 26.2/18.5 result.
- Actual simulator and Mac browser fixture screenshots were inspected. Markdown scroll-dismissal, composer placeholder and tutorial contrast were corrected. Native control/accessibility and installed-device acceptance remain open. The user explicitly retained the Mac architecture while expanding iPhone-native controls.
- Independent recovery review identified and corrected desktop metadata-only history, stale native provenance, draft publication races and push-origin ambiguity. Attachment imports during restoration now persist atomically; seven core and three app recovery cases passed. Reading review identified stale restoration after user scrolling and an omitted bottom inset; fixes and targeted UI/math cases are awaiting CI.

Exact candidate/run evidence, ongoing owners and all remaining feature/release gaps are maintained in `ACCEPTANCE.md` and the platform implementation reports. A pending job, fixture render or source checkpoint is not full parity or a published build.
