#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
: "${DEVELOPMENT_TEAM:?Set the Apple Developer team that owns the app and App Group}"
: "${POCKET_LINUX_RUNTIME_INPUT:?Provide signed Linux bundles built from this release}"
version=$(python3 -c 'import tomllib; print(tomllib.load(open("Cargo.toml","rb"))["workspace"]["package"]["version"])')
python3 scripts/apple/stage-linux-runtime.py --input "$POCKET_LINUX_RUNTIME_INPUT" --required-version "$version"
bash scripts/apple/build-transport.sh
xcodegen generate --spec apple/project.yml
signing=()
if [[ -n "${POCKET_PROFILE_APP:-}" ]]; then
  : "${POCKET_PROFILE_WIDGETS:?Widget profile required}" "${POCKET_PROFILE_SHARE:?Share profile required}"
  signing=(CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=Apple Distribution"
    "POCKET_PROFILE_APP=$POCKET_PROFILE_APP" "POCKET_PROFILE_WIDGETS=$POCKET_PROFILE_WIDGETS" "POCKET_PROFILE_SHARE=$POCKET_PROFILE_SHARE")
fi
xcodebuild -project apple/CodexPocket.xcodeproj -scheme CodexPocket \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath ".local/apple-release/CodexPocket-$version.xcarchive" \
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" MARKETING_VERSION="$version" \
  CURRENT_PROJECT_VERSION="${BUILD_NUMBER:-1}" ${signing[@]+"${signing[@]}"} archive
# Export deliberately uses an explicit account-specific options file. Xcode's
# archive remains available if provisioning or App Store export needs correction.
if [[ -n "${EXPORT_OPTIONS_PLIST:-}" ]]; then
  xcodebuild -exportArchive -archivePath ".local/apple-release/CodexPocket-$version.xcarchive" \
    -exportOptionsPlist "$EXPORT_OPTIONS_PLIST" -exportPath ".local/apple-release/export-$version"
fi
