#!/bin/bash
set -euo pipefail
: "${POCKET_SIMULATOR_PRODUCTS:?Set the extracted Products directory}"
: "${POCKET_SIMULATOR_OUT:?Set the package and evidence directory}"
mkdir -p "$POCKET_SIMULATOR_OUT"
out=$(cd "$POCKET_SIMULATOR_OUT" && pwd)
app="$out/CodexPocket.app"
test ! -e "$app"
ditto "$POCKET_SIMULATOR_PRODUCTS/Debug-iphonesimulator/CodexPocket.app" "$app"
# XCTest bundles are test hosts, not app extensions. Keep the product's widgets
# and share extension and preserve the executable modes copied by ditto.
find "$app/PlugIns" -maxdepth 1 -type d -name '*.xctest' -exec rm -rf -- {} +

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

python3 - "$out" <<'PY'
import plistlib,sys
from pathlib import Path
out=Path(sys.argv[1])
for name in ['CodexPocket','PocketWidgets','PocketShare']:
    expected=plistlib.loads((out/(name+'.entitlements')).read_bytes())
    actual=plistlib.loads((out/(name+'-signed-entitlements.plist')).read_bytes())
    assert actual==expected,(name,actual)
    print(name+': signed App Group entitlement verified')
PY
ditto -c -k --norsrc --keepParent "$app" "$out/CodexPocket-1.0.1-ios-simulator-arm64.zip"
echo "Verified simulator package: $out/CodexPocket-1.0.1-ios-simulator-arm64.zip"
