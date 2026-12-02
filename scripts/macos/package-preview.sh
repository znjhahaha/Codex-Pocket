#!/bin/bash
# Build and exercise the test DMG on a fresh Apple Silicon macOS runner.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ "$(uname -s)/$(uname -m)" == Darwin/arm64 ]] || { echo 'Apple Silicon macOS is required' >&2; exit 1; }
source scripts/macos/build-bundle.sh
export POCKET_MACOS_PREVIEW=1
export POCKET_CODEX_TEAM_ID="${POCKET_CODEX_TEAM_ID:-2DC432GLL2}"
export TAURI_CONFIG='{"identifier":"dev.codexpocket.desktop.preview","productName":"Codex Pocket Preview"}'
unset POCKET_TEAM_ID
configure_macos_build
version="$(python3 -c 'import json; print(json.load(open("desktop/package.json"))["version"])')"
out="${POCKET_MACOS_OUTPUT:-$PWD/.local/macos-preview/$version}"
mkdir -p "$(dirname "$out")"
mkdir "$out"  # A failed attempt retains its own build diagnostics.
out="$(cd "$out" && pwd -P)"
work="$out/build"
disk="$work/disk"
mkdir -p "$disk"
name='Codex Pocket Preview.app'
app="$disk/$name"
contents="$app/Contents"
payload="$contents/Resources/runtime"
build_macos_bundle "$app" "$work"
# ServiceManagement locates the plist by its bundled filename. launchd uses
# its Label, which must be distinct from the official app's login item.
plutil -replace Label -string dev.codexpocket.desktop.preview.login "$contents/Library/LaunchAgents/dev.codexpocket.login.plist"
python3 scripts/macos/info.py "$contents/Info.plist" "$version" --preview
while IFS= read -r -d '' binary; do
  if [[ "$(file -b "$binary")" == *Mach-O* ]]; then
    codesign --force --sign - --timestamp=none "$binary"
  fi
done < <(find "$contents/MacOS" "$payload" -type f -print0)
python3 scripts/macos/manifest.py "$payload" "$version" "$POCKET_BUILD_ID"
codesign --force --sign - --identifier dev.codexpocket.desktop.preview --timestamp=none "$app"
ln -s /Applications "$disk/Applications"
dmg="$out/Codex-Pocket-$version-arm64-test.dmg"
hdiutil create -volname 'Codex Pocket Preview' -srcfolder "$disk" -format UDZO "$dmg"
hdiutil verify "$dmg"
mount="$work/mounted"
mkdir "$mount"
hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$dmg"
trap 'hdiutil detach "$mount"' EXIT
[[ -L "$mount/Applications" && "$(readlink "$mount/Applications")" == /Applications ]]
mounted="$mount/$name"
codesign --verify --deep --strict --verbose=2 "$mounted"
python3 scripts/macos/dependencies.py "$mounted"
python3 scripts/macos/verify-preview.py "$mounted" "$work" "$version" "$POCKET_BUILD_ID" | tee "$out/preview-checks.txt"
hdiutil detach "$mount"
trap - EXIT
printf 'Verified test DMG %s\n' "$dmg"
