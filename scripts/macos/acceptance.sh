#!/bin/bash
set -euo pipefail
[[ "$(uname -s)" == Darwin ]] || exit 1
: "${POCKET_MACOS_ACCEPTANCE:?Set to 1 to inspect the installed app and local helper}"
[[ "$POCKET_MACOS_ACCEPTANCE" == 1 ]] || exit 1
app="${POCKET_MACOS_APP:-/Applications/Codex Pocket.app}"
codesign --verify --deep --strict "$app"
spctl --assess --type execute "$app"
xcrun stapler validate "$app"
"$app/Contents/MacOS/pocket-login" Status
python3 - "$HOME/Library/Application Support/CodexPocket" <<'PY'
import json, subprocess, sys
from pathlib import Path
root = Path(sys.argv[1]).resolve()
record = json.loads((root/'desktop-install.json').read_text())
assert record['installRoot'] == str(root)
state = Path(record['stateDirectory'])
assert state == root/'agent'
binary = root/'bin'/record['generation']/'pocket-agent'
result = json.loads(subprocess.check_output([str(binary),'health','--state',str(state),'--json']))
assert result['protocol'] == 1 and result['helperRuntime']['generation'] == record['generation']
print('Authenticated helper generation confirmed; native desktop and phone interaction gates remain manual.')
PY
