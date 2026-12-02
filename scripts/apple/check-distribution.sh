#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
version=$(python3 -c 'import tomllib; print(tomllib.load(open("Cargo.toml","rb"))["workspace"]["package"]["version"])')
python3 scripts/apple/distribution-check.py version "$version"
bash -n scripts/apple/archive-ios.sh
bash -n scripts/macos/package.sh
settings=$(mktemp)
trap 'rm -f "$settings"' EXIT
for mapping in CodexPocket:fixture-app PocketWidgets:fixture-widget PocketShare:fixture-share; do
  target=${mapping%%:*}
  xcodebuild -project apple/CodexPocket.xcodeproj -target "$target" -configuration Release \
    -sdk iphoneos -showBuildSettings -json \
    POCKET_PROFILE_APP=fixture-app POCKET_PROFILE_WIDGETS=fixture-widget POCKET_PROFILE_SHARE=fixture-share > "$settings"
  python3 - "$settings" "$target" "${mapping#*:}" "$version" <<'PY'
import json, sys
values, = [row["buildSettings"] for row in json.load(open(sys.argv[1])) if row["target"] == sys.argv[2]]
assert values["PROVISIONING_PROFILE_SPECIFIER"] == sys.argv[3], sys.argv[2]
assert values["MARKETING_VERSION"] == sys.argv[4], sys.argv[2]
PY
done
