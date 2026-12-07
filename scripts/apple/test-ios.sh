#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
phase="${1:-all}"
test_options=()
if [[ -n "${POCKET_IOS_ONLY_TEST:-}" ]]; then
  IFS=',' read -r -a selected_tests <<< "$POCKET_IOS_ONLY_TEST"
  for selected_test in "${selected_tests[@]}"; do test_options+=("-only-testing:$selected_test"); done
fi
if [[ -n "${POCKET_IOS_TEST_TIME_LIMIT:-}" ]]; then
  [[ "$POCKET_IOS_TEST_TIME_LIMIT" =~ ^[1-9][0-9]*$ ]] || exit 2
  test_options+=(-test-timeouts-enabled YES -default-test-execution-time-allowance "$POCKET_IOS_TEST_TIME_LIMIT" -maximum-test-execution-time-allowance "$POCKET_IOS_TEST_TIME_LIMIT")
fi
case "$phase" in all|build|compile-tests|run-tests|test|compat) ;; *) echo 'Usage: test-ios.sh [all|build|compile-tests|run-tests|test|compat]' >&2; exit 2;; esac

if [[ "$phase" == all || "$phase" == build ]]; then
# Parse every app/extension/test source before the expensive native build. The
# domain package is compiled below; this catches UI syntax errors immediately.
sources=()
while IFS= read -r -d '' source; do sources+=("$source"); done < <(find apple/ios -type f -name '*.swift' -print0)
xcrun swiftc -frontend -parse -D DEBUG "${sources[@]}"
swift test --package-path apple/Packages/PocketCore
python3 scripts/apple/stage-linux-runtime.py
bash scripts/apple/build-transport.sh
xcodegen generate --spec apple/project.yml
fi
select_device() {
  xcrun simctl list devices available -j | python3 -c '
import json,sys
runtime = "com.apple.CoreSimulator.SimRuntime.iOS-" + sys.argv[1].replace(".", "-")
devices = [d for d in json.load(sys.stdin)["devices"].get(runtime, []) if d.get("isAvailable") and d["name"].startswith("iPhone")]
if not devices: sys.exit("Missing required iPhone simulator runtime: " + runtime)
device = next((d for d in devices if d["name"] == "iPhone 16"), devices[0])
print(device["udid"])
' "$1"
}
if [[ "$phase" == compile-tests ]]; then
  device=$(select_device "${POCKET_IOS_SIMULATOR_RUNTIME:-26.2}")
  xcodebuild -project apple/CodexPocket.xcodeproj -scheme CodexPocket \
    -destination "platform=iOS Simulator,id=$device" -derivedDataPath .local/apple-derived \
    CODE_SIGNING_ALLOWED=NO build-for-testing
fi
test_runner() {
  if [[ -n "${POCKET_XCTEST_PRODUCTS:-}" ]]; then
    plans=("$POCKET_XCTEST_PRODUCTS"/*.xctestrun)
    [[ ${#plans[@]} == 1 && -f "${plans[0]}" ]]
    runner=(-xctestrun "${plans[0]}")
  else
    runner=(-project apple/CodexPocket.xcodeproj -scheme CodexPocket -derivedDataPath .local/apple-derived CODE_SIGNING_ALLOWED=NO)
  fi
}
if [[ "$phase" == all || "$phase" == test || "$phase" == run-tests ]]; then
device=$(select_device "${POCKET_IOS_SIMULATOR_RUNTIME:-26.2}")
xcrun simctl bootstatus "$device" -b
open -a Simulator
action=test
if [[ "$phase" == run-tests ]]; then action=test-without-building; fi
test_runner
xcodebuild "${runner[@]}" \
  -destination "platform=iOS Simulator,id=$device" \
  -parallel-testing-enabled NO \
  ${test_options[@]+"${test_options[@]}"} -resultBundlePath "${POCKET_IOS_RESULT_BUNDLE:-.local/apple-tests.xcresult}" "$action"
fi

# The same SDK-built app must still run at the supported iOS 18 floor.
# Keep this focused on app behavior and native chrome rather than rerunning
# every domain and editor scenario already exercised above.
if [[ ( "$phase" == all || "$phase" == compat ) && -n "${POCKET_IOS_COMPAT_RUNTIME:-}" ]]; then
  # Release the previous simulator before booting the compatibility runtime.
  # Reusing compiled products does not mean the first device has stopped.
  device=$(select_device "${POCKET_IOS_SIMULATOR_RUNTIME:-26.2}")
  device_state=$(xcrun simctl list devices -j | python3 -c '
import json,sys
devices = [d for group in json.load(sys.stdin)["devices"].values() for d in group]
print(next(d["state"] for d in devices if d["udid"] == sys.argv[1]))
' "$device")
  if [[ "$device_state" != Shutdown ]]; then xcrun simctl shutdown "$device"; fi
  test_runner
  compatibility=$(select_device "$POCKET_IOS_COMPAT_RUNTIME")
  xcrun simctl bootstatus "$compatibility" -b
  compatibility_options=()
  if [[ -z "${POCKET_IOS_ONLY_TEST:-}" ]]; then
    compatibility_options=(-only-testing:PocketAppTests -only-testing:PocketUITests/NativeChromeUITests
      -only-testing:PocketUITests/ConversationImageGalleryUITests
      -only-testing:PocketUITests/ReadingPositionUITests
      -only-testing:PocketUITests/ConversationPermissionsUITests
      -only-testing:PocketUITests/StashEditingUITests/testFollowCompletedNoteLinkAndReturnToSource
      -only-testing:PocketUITests/PocketUITests/testChildReaderPreservesParentDraft)
  fi
  xcodebuild "${runner[@]}" \
    -destination "platform=iOS Simulator,id=$compatibility" \
    -parallel-testing-enabled NO \
    ${test_options[@]+"${test_options[@]}"} ${compatibility_options[@]+"${compatibility_options[@]}"} \
    -resultBundlePath .local/apple-tests-compat.xcresult test-without-building
fi
