#!/bin/bash
set -euo pipefail
: "${VERSION:?Set the three-component marketing version}" "${BUILD_NUMBER:?Set the iPhone build number}"
: "${POCKET_LINUX_RUNTIME_INPUT:?Provide the signed Linux hosts for VERSION}"
: "${POCKET_PREVIEW_OUT:?Set the output directory for the unsigned device IPA}"
[[ "$BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]] || { echo "Expected a positive integer BUILD_NUMBER" >&2; exit 2; }

root=$(cd "$(dirname "$0")/../.." && pwd)
python3 "$root/scripts/apple/distribution-check.py" version "$VERSION"
python3 "$root/scripts/apple/stage-linux-runtime.py" --input "$POCKET_LINUX_RUNTIME_INPUT" --required-version "$VERSION"
mkdir -p "$POCKET_PREVIEW_OUT"
out=$(cd "$POCKET_PREVIEW_OUT" && pwd)
work=$(mktemp -d "$out/.iphone-preview.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
cd "$root"
bash scripts/apple/build-transport.sh
xcodegen generate --spec apple/project.yml
xcodebuild -project apple/CodexPocket.xcodeproj -scheme CodexPocket -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -archivePath "$work/Pocket.xcarchive" \
  ARCHS=arm64 MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" CODE_SIGNING_ALLOWED=NO archive

mkdir "$work/Payload"
app="$work/Payload/CodexPocket.app"
ditto "$work/Pocket.xcarchive/Products/Applications/CodexPocket.app" "$app"
for bundle in "$app" "$app"/PlugIns/*.appex; do
  plutil -insert PocketPreviewAppGroup -string group.dev.codexpocket.ios "$bundle/Info.plist"
done
name="Codex-Pocket-$VERSION-iphoneos-unsigned.ipa"
ditto -c -k --norsrc --keepParent "$work/Payload" "$work/$name"
ditto -x -k "$work/$name" "$work/unpacked"
python3 scripts/apple/verify-preview-ios.py "$work/unpacked/Payload" "$VERSION" "$BUILD_NUMBER"
mv -f -- "$work/$name" "$out/$name"
echo "Verified device IPA: $out/$name"
