#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
# Parse every app/extension/test source before the expensive native build. The
# domain package is compiled below; this catches UI syntax errors immediately.
sources=()
while IFS= read -r -d '' source; do sources+=("$source"); done < <(find apple/ios -type f -name '*.swift' -print0)
xcrun swiftc -frontend -parse -D DEBUG "${sources[@]}"
swift test --package-path apple/Packages/PocketCore
python3 scripts/apple/stage-linux-runtime.py
bash scripts/apple/build-transport.sh
xcodegen generate --spec apple/project.yml
device=$(xcrun simctl list devices available -j | python3 -c 'import json,sys; d=json.load(sys.stdin); print(next(x["udid"] for k,v in d["devices"].items() if "iOS" in k for x in v if x.get("isAvailable") and "iPhone" in x["name"]))')
xcrun simctl bootstatus "$device" -b
open -a Simulator
xcodebuild -project apple/CodexPocket.xcodeproj -scheme CodexPocket \
  -destination "platform=iOS Simulator,id=$device" \
  -parallel-testing-enabled NO \
  -derivedDataPath .local/apple-derived CODE_SIGNING_ALLOWED=NO \
  -resultBundlePath .local/apple-tests.xcresult test
