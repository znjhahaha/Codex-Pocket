set -eu
umask 077
root=@ROOT@
state=@STATE@
want=@GENERATION@
bin="$root/versions/$want"
export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:$PATH"
for path in "$HOME/.local" "$HOME/.local/state" "$HOME/.local/state/codex-pocket" "$state" "$HOME/.codex"; do
  [ ! -L "$path" ] || exit 62
  mkdir -p -- "$path"
done
for path in "$state/config.json" "$root/active" "$root/active.new" "$root/launch" "$root/launch.new" "$state/host.log"; do [ ! -L "$path" ] || exit 62; done
if [ ! -f "$state/config.json" ]; then
  "$bin/pocket-agent" init --state "$state" --lan-bind 127.0.0.1:@PORT@ --policy lan --json </dev/null >/dev/null
fi
previous=$(head -c 64 "$root/active" 2>/dev/null || true)
case "$previous" in *[!0-9a-f]*) previous= ;; esac
[ "${#previous}" -eq 64 ] || previous=
healthy() { "$root/versions/$1/pocket-agent" health --state "$state" --json </dev/null 2>/dev/null | grep -q "\"generation\":\"$1\""; }
# Adding another phone must not replace a healthy installed host with the
# bootstrap embedded in the phone. Host updates are an explicit host operation.
if [ -n "$previous" ] && healthy "$previous"; then
  "$root/versions/$previous/pocket-agent" pair --state "$state" --json </dev/null >/dev/null
  cat "$state/pairing-qr.json"
  exit 0
fi
cat > "$root/launch.new" <<'POCKET_LAUNCH'
#!/bin/sh
generation=$(head -c 64 @ROOT@/active) || exit 78
case "$generation" in *[!0-9a-f]*) exit 78 ;; esac
[ "${#generation}" -eq 64 ] || exit 78
exec @ROOT@/versions/"$generation"/pocket-agent run --state @STATE@
POCKET_LAUNCH
chmod 700 "$root/launch.new"
mv -f -- "$root/launch.new" "$root/launch"
service=no
if command -v systemctl >/dev/null 2>&1 && systemctl --user show-environment >/dev/null 2>&1; then
  if [ "$(loginctl show-user "$(id -un)" --property=Linger --value 2>/dev/null)" = yes ]; then service=yes; fi
fi
hosts() {
  for entry in /proc/[0-9]*; do
    case "$(readlink "$entry/exe" 2>/dev/null || true)" in "$root"/versions/*/pocket-agent|"$root"/versions/*/pocket-agent" (deleted)")
      if tr '\000' '\n' < "$entry/cmdline" 2>/dev/null | grep -qx run; then printf '%s\n' "${entry#/proc/}"; fi ;;
    esac
  done
}
stop_host() {
  if command -v systemctl >/dev/null 2>&1; then systemctl --user stop codex-pocket.service >/dev/null 2>&1 || true; fi
  n=0
  while pids=$(hosts) && [ -n "$pids" ]; do
    kill $pids 2>/dev/null || true
    n=$((n+1)); [ "$n" -lt 15 ] || exit 63
    sleep 1
  done
}
start_host() {
  printf '%s\n' "$1" > "$root/active.new"
  mv -f -- "$root/active.new" "$root/active"
  if [ "$service" = yes ]; then
    systemctl --user daemon-reload
    systemctl --user enable codex-pocket.service >/dev/null 2>&1
    systemctl --user restart codex-pocket.service
  else
    nohup "$root/launch" </dev/null >>"$state/host.log" 2>&1 &
  fi
  n=0
  until healthy "$1"; do n=$((n+1)); [ "$n" -lt 30 ] || return 1; sleep 1; done
}
if ! healthy "$want"; then
  stop_host
  if [ "$service" = yes ]; then
    for path in "$HOME/.config" "$HOME/.config/systemd" "$HOME/.config/systemd/user"; do
      [ ! -L "$path" ] || exit 62
      mkdir -p -- "$path"
    done
    [ ! -L "$HOME/.config/systemd/user/codex-pocket.service" ] || exit 62
    # A shell wrapper keeps unusual home names out of systemd's quoting grammar.
    escaped=$(printf '%s' "$root/launch" | sed 's/\\/\\\\/g;s/"/\\"/g;s/%/%%/g')
    printf '[Unit]\nDescription=Codex Pocket\n[Service]\nExecStart="%s"\nRestart=on-failure\nRestartSec=2\nKillMode=process\n[Install]\nWantedBy=default.target\n' "$escaped" > "$HOME/.config/systemd/user/codex-pocket.service"
  fi
  if ! start_host "$want"; then
    stop_host
    [ -n "$previous" ] && [ "$previous" != "$want" ] || exit 63
    start_host "$previous" || exit 63
    exit 64
  fi
fi
"$bin/pocket-agent" pair --state "$state" --json </dev/null >/dev/null
cat "$state/pairing-qr.json"
