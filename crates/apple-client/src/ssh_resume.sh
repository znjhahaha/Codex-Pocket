set -eu
[ "$(uname -s)" = Linux ] || exit 61
home=$(cd -P -- "$HOME" && pwd -P)
root="$home/.local/share/codex-pocket"
state="$home/.local/state/codex-pocket/agent"
generation=$(head -c 64 "$root/active" 2>/dev/null) || exit 65
case "$generation" in *[!0-9a-f]*) exit 65 ;; esac
agent="$root/versions/$generation/pocket-agent"
[ "${#generation}" -eq 64 ] && [ -x "$agent" ] && [ -x "$root/launch" ] || exit 65
alive() { "$agent" health --state "$state" --json </dev/null >/dev/null 2>&1; }
if alive; then exit 0; fi
if command -v systemctl >/dev/null 2>&1 && systemctl --user is-enabled --quiet codex-pocket.service 2>/dev/null; then
  systemctl --user start codex-pocket.service
else
  umask 077
  nohup "$root/launch" </dev/null >>"$state/host.log" 2>&1 &
fi
n=0
until alive; do n=$((n+1)); [ "$n" -lt 20 ] || exit 63; sleep 1; done
