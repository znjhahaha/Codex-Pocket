#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || { echo 'Apple Silicon macOS is required' >&2; exit 1; }
: "${POCKET_SIGN_IDENTITY:?Developer ID Application identity required}"
: "${POCKET_TEAM_ID:?Pocket Apple Team ID required}"
: "${POCKET_CODEX_TEAM_ID:?Verified Codex publisher Team ID required}"
: "${POCKET_NOTARY_PROFILE:?Keychain notarytool profile required}"
: "${POCKET_SPARKLE_DIR:?Extracted official Sparkle distribution required}"
: "${POCKET_SPARKLE_PUBLIC_KEY:?Sparkle Ed25519 public key required}"
: "${POCKET_UPDATE_BASE_URL:?HTTPS release directory required}"
[[ "$POCKET_TEAM_ID" =~ ^[A-Z0-9]{10}$ && "$POCKET_CODEX_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || exit 1
[[ "$POCKET_UPDATE_BASE_URL" == https://* ]] || exit 1
test -d "$POCKET_SPARKLE_DIR/Sparkle.framework"
test -x "$POCKET_SPARKLE_DIR/bin/generate_appcast"
export MACOSX_DEPLOYMENT_TARGET=14.0 CARGO_INCREMENTAL=0
# ssh2/OpenSSL must not retain links into the build machine's Homebrew prefix.
export OPENSSL_STATIC=1
export OPENSSL_DIR="${OPENSSL_DIR:-$(brew --prefix openssl@3)}"
test -f "$OPENSSL_DIR/lib/libssl.a" && test -f "$OPENSSL_DIR/lib/libcrypto.a"
unset LIBSSH2_SYS_USE_PKG_CONFIG
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/.local/apple-target}"
export POCKET_BUILD_ID="${POCKET_BUILD_ID:-$(git rev-parse --short=12 HEAD)}"
version="$(python3 -c 'import json; print(json.load(open("desktop/package.json"))["version"])')"
out="${POCKET_MACOS_OUTPUT:-$PWD/.local/macos-release/$version}"
test ! -e "$out" || { echo 'Output exists; choose a new POCKET_MACOS_OUTPUT' >&2; exit 1; }
mkdir -p "$out"
python3 native/p2p/prepare.py
native="$CARGO_TARGET_DIR/p2p-macos"
cmake -S native/p2p -B "$native" -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DPOCKET_P2P_DEPS="$PWD/.local/p2p"
cmake --build "$native" --config Release --parallel 4
ctest --test-dir "$native" --output-on-failure
cargo build --locked --release -p pocket-agent -p pocket-bridge
cargo build --locked --release --manifest-path crates/runtime-host/Cargo.toml --bin pocket-runtime-host
(cd desktop; npm ci --no-audit --no-fund; npm run build; cargo build --locked --release --features pocket-desktop/custom-protocol \
  -p pocket-desktop -p pocket-desktop-runtime --bin pocket-desktop --bin pocket-supervisor --bin pocket-upgrade --bin pocket-launcher)
app="$out/Codex Pocket.app"
contents="$app/Contents"
payload="$contents/Resources/runtime"
mkdir -p "$contents/MacOS" "$payload" "$contents/Frameworks" "$contents/Library/LaunchAgents"
cp "$CARGO_TARGET_DIR/release/pocket-desktop" "$contents/MacOS/"
for name in pocket-agent pocket-bridge pocket-supervisor pocket-upgrade pocket-runtime-host pocket-launcher; do
  cp "$CARGO_TARGET_DIR/release/$name" "$payload/$name"
done
cp "$native/libpocket-p2p.dylib" "$payload/"
# libdatachannel uses a versioned real file. Flatten to the loader's fixed name.
channel="$(find "$native/libdatachannel" -type f -name 'libdatachannel*.dylib' | head -n 1)"
test -n "$channel"; cp "$channel" "$payload/libdatachannel.dylib"
install_name_tool -id '@loader_path/libdatachannel.dylib' "$payload/libdatachannel.dylib"
old="$(otool -L "$payload/libpocket-p2p.dylib" | awk '/libdatachannel/{print $1}')"
test -n "$old"; install_name_tool -change "$old" '@loader_path/libdatachannel.dylib' "$payload/libpocket-p2p.dylib"
install_name_tool -id '@loader_path/libpocket-p2p.dylib' "$payload/libpocket-p2p.dylib"
cp native/p2p/dependencies.lock.json "$payload/P2P-THIRD-PARTY.txt"
mkdir -p "$contents/Resources/licenses"
cp native/p2p/licenses/*.txt "$contents/Resources/licenses/"
# Supply Finder and Dock icons from the existing Pocket artwork.
iconset="$out/Pocket.iconset"; mkdir "$iconset"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" desktop/src-tauri/icons/icon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z "$double" "$double" desktop/src-tauri/icons/icon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$contents/Resources/Pocket.icns"
# Optional tunnel binary must be an explicit, verified arm64 distribution.
if [[ -n "${POCKET_CLOUDFLARED:-}" ]]; then
  : "${POCKET_CLOUDFLARED_SHA256:?Verified cloudflared distribution digest required}"
  actual="$(shasum -a 256 "$POCKET_CLOUDFLARED" | cut -d ' ' -f 1)"
  [[ "$actual" == "$POCKET_CLOUDFLARED_SHA256" ]] || exit 1
  cp "$POCKET_CLOUDFLARED" "$payload/cloudflared"
fi
xcrun swiftc -parse-as-library -O -target arm64-apple-macos14.0 apple/macos/Login/main.swift -o "$contents/MacOS/pocket-login"
xcrun swiftc -O -target arm64-apple-macos14.0 apple/macos/LoginHelper/main.swift -o "$contents/MacOS/pocket-login-helper"
cp apple/macos/dev.codexpocket.login.plist "$contents/Library/LaunchAgents/"
ditto "$POCKET_SPARKLE_DIR/Sparkle.framework" "$contents/Frameworks/Sparkle.framework"
python3 scripts/macos/info.py "$contents/Info.plist" "$version"
# Sign inside-out. Never use --deep to conceal unsigned nested components.
while IFS= read -r -d '' binary; do
  if file "$binary" | grep -q 'Mach-O'; then
    codesign --force --options runtime --timestamp --sign "$POCKET_SIGN_IDENTITY" "$binary"
  fi
done < <(find "$contents/MacOS" "$payload" -type f -print0)
# Sign the embedded helpers before sealing the framework. The downloader carries its own entitlements.
framework="$contents/Frameworks/Sparkle.framework"
helpers="$framework/Versions/Current"
sign=(codesign --force --options runtime --timestamp --sign "$POCKET_SIGN_IDENTITY")
for helper in "$helpers"/XPCServices/*.xpc; do
  [[ -d "$helper" ]] || continue
  if [[ "$helper" == */Downloader.xpc ]]; then
    "${sign[@]}" --preserve-metadata=entitlements "$helper"
  else
    "${sign[@]}" "$helper"
  fi
done
"${sign[@]}" "$helpers/Autoupdate"
"${sign[@]}" "$helpers/Updater.app"
"${sign[@]}" "$framework"
python3 scripts/macos/manifest.py "$payload" "$version" "$POCKET_BUILD_ID"
codesign --force --options runtime --timestamp --sign "$POCKET_SIGN_IDENTITY" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
codesign --verify --strict -R "=anchor apple generic and certificate leaf[subject.OU] = \"$POCKET_TEAM_ID\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists" "$app"
ditto -c -k --keepParent "$app" "$out/notarize.zip"
xcrun notarytool submit "$out/notarize.zip" --keychain-profile "$POCKET_NOTARY_PROFILE" --wait
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose "$app"
# Every executable dependency must be bundled or provided by macOS.
python3 scripts/macos/dependencies.py "$app"
mkdir "$out/disk"
ditto "$app" "$out/disk/Codex Pocket.app"
ln -s /Applications "$out/disk/Applications"
dmg="$out/Codex-Pocket-$version-arm64.dmg"
hdiutil create -volname 'Codex Pocket' -srcfolder "$out/disk" -format UDZO "$dmg"
codesign --sign "$POCKET_SIGN_IDENTITY" --timestamp "$dmg"
xcrun notarytool submit "$dmg" --keychain-profile "$POCKET_NOTARY_PROFILE" --wait
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
mkdir "$out/feed"; cp "$dmg" "$out/feed/"
# Local signing uses the existing Keychain. Hosted runners supply the same Sparkle identity.
appcast=("$POCKET_SPARKLE_DIR/bin/generate_appcast" --download-url-prefix "${POCKET_UPDATE_BASE_URL%/}/")
if [[ -n "${POCKET_SPARKLE_KEY_FILE:-}" ]]; then appcast+=(--ed-key-file "$POCKET_SPARKLE_KEY_FILE"); fi
"${appcast[@]}" "$out/feed"
test -s "$out/feed/appcast.xml"
printf 'Signed artifacts: %s\n' "$out"
