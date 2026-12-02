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
unset POCKET_MACOS_PREVIEW
source scripts/macos/build-bundle.sh
configure_macos_build
version="$(python3 -c 'import json; print(json.load(open("desktop/package.json"))["version"])')"
out="${POCKET_MACOS_OUTPUT:-$PWD/.local/macos-release/$version}"
test ! -e "$out" || { echo 'Output exists; choose a new POCKET_MACOS_OUTPUT' >&2; exit 1; }
mkdir -p "$out"
app="$out/Codex Pocket.app"
contents="$app/Contents"
payload="$contents/Resources/runtime"
build_macos_bundle "$app" "$out"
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
