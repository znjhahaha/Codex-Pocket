#!/bin/bash
set -euo pipefail
: "${POCKET_SIMULATOR_PRODUCTS:?Set the extracted Products directory}"
: "${POCKET_SIMULATOR_OUT:?Set the package and evidence directory}"
root=$(cd "$(dirname "$0")/../.." && pwd)
mkdir -p "$POCKET_SIMULATOR_OUT"
out=$(cd "$POCKET_SIMULATOR_OUT" && pwd)
app="$out/CodexPocket.app"
test ! -e "$app"
ditto "$POCKET_SIMULATOR_PRODUCTS/Debug-iphonesimulator/CodexPocket.app" "$app"
# XCTest bundles are test hosts, not app extensions. Keep the product's widgets
# and share extension and preserve the executable modes copied by ditto.
find "$app/PlugIns" -maxdepth 1 -type d -name '*.xctest' -exec rm -rf -- {} +

runtime=$(xcrun simctl list runtimes -j | python3 -c '
import json,sys
items=[r for r in json.load(sys.stdin)["runtimes"] if r.get("isAvailable") and r["identifier"].startswith("com.apple.CoreSimulator.SimRuntime.iOS-")]
print(max(items,key=lambda r:tuple(map(int,r["version"].split("."))))["identifier"])
')
device=$(xcrun simctl create PocketSimulatorStartup com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro "$runtime")
trap 'xcrun simctl shutdown "$device" >/dev/null 2>&1 || true; xcrun simctl delete "$device" >/dev/null 2>&1 || true' EXIT
xcrun simctl bootstatus "$device" -b

# Reproduce the reported failure with the original, unsigned build. Test the
# app's ordinary launch, never --ui-fixture (which creates a temporary store).
xcrun simctl install "$device" "$app"
xcrun simctl launch "$device" dev.codexpocket.ios
sleep 5
xcrun simctl spawn "$device" log show --last 1m --style compact --predicate 'process == "CodexPocket"' > "$out/unsigned-launch.log"
grep -q 'client is not entitled' "$out/unsigned-launch.log"
xcrun simctl io "$device" screenshot "$out/unsigned-launch.png"
xcrun simctl terminate "$device" dev.codexpocket.ios || true
xcrun simctl uninstall "$device" dev.codexpocket.ios

# Simulator entitlements use an ad-hoc signature; no Apple account or device
# provisioning profile is involved. All three bundles retain the same group.
python3 - "$app" "$out" <<'PY'
import plistlib,sys
from pathlib import Path
app,out=map(Path,sys.argv[1:])
for bundle in [*sorted((app/'PlugIns').glob('*.appex')),app]:
    info=plistlib.loads((bundle/'Info.plist').read_bytes())
    assert info['CFBundleSupportedPlatforms']==['iPhoneSimulator']
    group=info.get('PocketPreviewAppGroup','group.dev.codexpocket.ios')
    entitlements={'com.apple.security.application-groups':[group]}
    (out/(bundle.stem+'.entitlements')).write_bytes(plistlib.dumps(entitlements))
PY
for bundle in "$app"/PlugIns/*.appex "$app"; do
  name=$(basename "$bundle"); name=${name%.*}
  codesign --force --sign - --entitlements "$out/$name.entitlements" "$bundle"
  codesign --verify --strict "$bundle"
  codesign -d --entitlements :- "$bundle" > "$out/$name-signed-entitlements.plist"
done

xcrun simctl install "$device" "$app"
xcrun simctl launch "$device" dev.codexpocket.ios
group=$(xcrun simctl get_app_container "$device" dev.codexpocket.ios group.dev.codexpocket.ios)
python3 - "$group/Pocket/pocket.sqlite" <<'PY'
import sqlite3,sys,time
from pathlib import Path
database=Path(sys.argv[1])
for attempt in range(30):
    if database.is_file():
        with sqlite3.connect(f'file:{database}?mode=ro',uri=True) as connection:
            tables={row[0] for row in connection.execute("select name from sqlite_master where type='table'")}
        if {'records','outbox','notes'} <= tables:
            print('Normal app startup created the shared Pocket database and all required tables')
            break
    time.sleep(1)
else:
    raise SystemExit('Normal app startup did not create the shared Pocket database')
PY
xcrun simctl io "$device" screenshot "$out/signed-launch.png"
xcrun simctl spawn "$device" log show --last 1m --style compact --predicate 'process == "CodexPocket"' > "$out/signed-launch.log"
ditto -c -k --norsrc --keepParent "$app" "$out/CodexPocket-1.0.1-ios-simulator-arm64.zip"
echo "Verified simulator package: $out/CodexPocket-1.0.1-ios-simulator-arm64.zip"
