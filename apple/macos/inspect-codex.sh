#!/bin/bash
# Read-only inspection of the official macOS artifact. Does not launch its code.
set -euo pipefail
[[ "$(uname -s)" == Darwin ]] || { echo 'macOS required for Apple signature verification' >&2; exit 1; }
cd "$(dirname "$0")/../.."
out="${POCKET_CODEX_PROBE_OUTPUT:-$PWD/.local/codex-macos-probe}"
[[ ! -e "$out" ]] || { echo 'Choose a new POCKET_CODEX_PROBE_OUTPUT' >&2; exit 1; }
mkdir -p "$out"
out="$(cd "$out" && pwd -P)"
dmg="${POCKET_CODEX_DMG:-$out/ChatGPT.dmg}"
if [[ -z "${POCKET_CODEX_DMG:-}" ]]; then
  curl --fail --location --proto '=https' --proto-redir '=https' --max-time 300 \
    --output "$dmg" 'https://persistent.oaistatic.com/codex-app-prod/ChatGPT.dmg'
fi
mount="$out/mount"; mkdir "$mount"
mounted=0
cleanup() { if [[ "$mounted" == 1 ]]; then hdiutil detach "$mount" -quiet; fi; }
trap cleanup EXIT
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mount" "$dmg" > "$out/mount.txt"
mounted=1
app="$mount/ChatGPT.app"
test -d "$app"
codesign --display --verbose=4 "$app" 2> "$out/codesign.txt"
codesign --verify --deep --strict -R '=anchor apple generic and identifier "com.openai.codex" and certificate leaf[subject.OU] = "2DC432GLL2"' "$app" 2> "$out/signature-verification.txt"
plutil -convert json -o "$out/Info.json" "$app/Contents/Info.plist"
cli="$app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
test -f "$cli"
file "$app/Contents/MacOS/ChatGPT" "$cli" > "$out/executables.txt"
codesign --display --verbose=4 "$cli" 2> "$out/cli-codesign.txt"
python3 - "$out/Info.json" <<'PY'
import json, sys
info=json.load(open(sys.argv[1]))
assert info['CFBundleIdentifier']=='com.openai.codex'
assert info['CFBundleExecutable']=='ChatGPT'
print(json.dumps({key:info.get(key) for key in ['CFBundleIdentifier','CFBundleExecutable','CFBundleShortVersionString','CFBundleVersion']},indent=2))
PY
spctl --assess --type execute --verbose=4 "$app" > "$out/gatekeeper.txt" 2>&1
printf 'Static metadata and Apple signature/Gatekeeper evidence: %s\n' "$out"
