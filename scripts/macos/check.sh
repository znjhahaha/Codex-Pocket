#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ "$(uname -s)" == Darwin ]] || { echo 'macOS with Xcode command line tools is required' >&2; exit 1; }
export MACOSX_DEPLOYMENT_TARGET=14.0 CARGO_PROFILE_DEV_DEBUG=0 CARGO_PROFILE_TEST_DEBUG=0 CARGO_INCREMENTAL=0
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/.local/apple-target}"
mkdir -p "$CARGO_TARGET_DIR/macos-tools"
# Always type-check the shipped architecture, even on Intel macOS runners.
rustup target add aarch64-apple-darwin
cargo check --locked --target aarch64-apple-darwin --workspace --tests
cargo check --locked --target aarch64-apple-darwin --manifest-path crates/runtime-host/Cargo.toml --bins --tests
cargo check --locked --target aarch64-apple-darwin --manifest-path desktop/Cargo.toml --workspace --tests
cargo check --locked --workspace
cargo test --locked -p pocket-core -p codex-cli-adapter -p pocket-network
cargo test --locked --manifest-path crates/runtime-ipc/Cargo.toml
cargo build --locked --manifest-path crates/runtime-host/Cargo.toml --bins
export MANAGED_RUNTIME_TEST_HOST="$CARGO_TARGET_DIR/debug/pocket-runtime-host"
cargo test --locked -p pocket-agent --lib native::
cargo test --locked -p pocket-agent --lib native_host::admission_tests::
cargo test --locked -p pocket-bridge --lib
cargo test --locked -p pocket-agent --lib broker::session_access::
cargo test --locked -p pocket-agent --lib session::
cargo test --locked -p pocket-agent --lib chunks::
cargo test --locked -p pocket-agent --lib history_questions::
cargo test --locked -p pocket-agent --lib history_media::
cargo test --locked -p pocket-agent --lib v02_push
cargo test --locked -p pocket-agent --lib broker::desktop_control::
cargo test --locked -p pocket-agent --lib managed_runtime::discovery::
(cd desktop; npm ci --no-audit --no-fund; npx --no-install playwright install chromium; npm test; npm run build; npx --no-install playwright test tests/macos-startup.spec.ts; cargo check --locked --workspace; cargo test --locked -p pocket-desktop-runtime --lib)
xcrun swiftc -parse-as-library -target "$(uname -m)-apple-macos14.0" apple/macos/Login/main.swift -o "$CARGO_TARGET_DIR/macos-tools/pocket-login"
xcrun swiftc -target "$(uname -m)-apple-macos14.0" apple/macos/LoginHelper/main.swift -o "$CARGO_TARGET_DIR/macos-tools/pocket-login-helper"
xcrun swiftc -parse-as-library -target arm64-apple-macos14.0 apple/macos/Login/main.swift -o "$CARGO_TARGET_DIR/macos-tools/pocket-login-arm64"
xcrun swiftc -target arm64-apple-macos14.0 apple/macos/LoginHelper/main.swift -o "$CARGO_TARGET_DIR/macos-tools/pocket-login-helper-arm64"
plutil -lint apple/macos/dev.codexpocket.login.plist
python3 -m unittest discover -s scripts/macos -p 'test_*.py'
