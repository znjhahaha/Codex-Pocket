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
version=$(python3 - "$app" "$out" <<'PY'
import plistlib,re,sys
from pathlib import Path
app,out=map(Path,sys.argv[1:])
main=plistlib.loads((app/'Info.plist').read_bytes())
version,build=main['CFBundleShortVersionString'],main['CFBundleVersion']
assert re.fullmatch(r'\d+\.\d+\.\d+',version),version
assert re.fullmatch(r'[1-9]\d*',build),build
assert {p.name for p in (app/'PlugIns').glob('*.appex')}=={'PocketWidgets.appex','PocketShare.appex'}
for bundle in [*sorted((app/'PlugIns').glob('*.appex')),app]:
    info=plistlib.loads((bundle/'Info.plist').read_bytes())
    assert info['CFBundleSupportedPlatforms']==['iPhoneSimulator']
    assert (info['CFBundleShortVersionString'],info['CFBundleVersion'])==(version,build),bundle.name
    group=info.get('PocketPreviewAppGroup','group.dev.codexpocket.ios')
    entitlements={'com.apple.security.application-groups':[group]}
    (out/(bundle.stem+'.entitlements')).write_bytes(plistlib.dumps(entitlements))
print(version)
PY
)
if [[ -n "${POCKET_LINUX_RUNTIME_INPUT:-}" ]]; then
  python3 "$(dirname "$0")/stage-linux-runtime.py" --input "$POCKET_LINUX_RUNTIME_INPUT" \
    --output "$app/LinuxRuntimes" --required-version "$version"
fi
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
ditto -c -k --norsrc --keepParent "$app" "$out/CodexPocket-$version-ios-simulator-arm64.zip"
echo "Verified simulator package: $out/CodexPocket-$version-ios-simulator-arm64.zip"
