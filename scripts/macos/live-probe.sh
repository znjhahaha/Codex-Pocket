#!/bin/bash
# Explicit, disposable-runner acceptance; never part of ordinary test startup.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ "$(uname -s)" == Darwin && "${POCKET_MACOS_LIVE_PROBE:-}" == 1 && "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]] || {
  echo 'Requires POCKET_MACOS_LIVE_PROBE=1 on a disposable GitHub-hosted macOS runner' >&2; exit 2;
}
export MACOSX_DEPLOYMENT_TARGET=14.0 CARGO_PROFILE_DEV_DEBUG=0 CARGO_PROFILE_TEST_DEBUG=0 CARGO_INCREMENTAL=0
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/.local/apple-target}"
# The publisher was independently verified in CI 46633877390; not caller-overridable.
export POCKET_CODEX_TEAM_ID=2DC432GLL2
exec python3 scripts/macos/live_probe.py
