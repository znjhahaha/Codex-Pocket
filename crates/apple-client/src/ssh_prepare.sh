set -eu
umask 077
root=@ROOT@
state=@STATE@
want=@GENERATION@
export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:$PATH"
for path in "$HOME/.local" "$HOME/.local/state" "$HOME/.local/state/codex-pocket" "$state" "$HOME/.codex"; do
  [ ! -L "$path" ] || exit 62
  mkdir -p -- "$path"
done
for path in "$state/config.json" "$root/active" "$root/active.new" "$root/launch" "$root/launch.new" "$state/host.log"; do [ ! -L "$path" ] || exit 62; done

# Pairing never replaces an installed host. A failed health read says nothing
# about whether that generation is still serving a write or a native task.
existing=no
if [ -e "$root/active" ]; then
  existing=yes
  want=$(cat "$root/active")
  case "$want" in *[!0-9a-f]*) exit 65 ;; esac
  [ "${#want}" -eq 64 ] || exit 65
fi
bin="$root/versions/$want"
[ ! -L "$bin" ] && [ ! -L "$bin/pocket-agent" ] && [ -x "$bin/pocket-agent" ] || exit 65
healthy() { "$bin/pocket-agent" health --state "$state" --json </dev/null 2>/dev/null | grep -q "\"generation\":\"$want\""; }
if [ ! -f "$state/config.json" ]; then
  [ "$existing" = no ] || exit 65
  "$bin/pocket-agent" init --state "$state" --lan-bind 127.0.0.1:@PORT@ --policy lan --json </dev/null >/dev/null
fi
if [ "$existing" = yes ] && healthy; then
  "$bin/pocket-agent" pair --state "$state" --json </dev/null >/dev/null
  cat "$state/pairing-qr.json"
  exit 0
fi

cat > "$root/launch.new" <<'POCKET_LAUNCH'
#!/bin/sh
generation=$(cat @ROOT@/active) || exit 78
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
if [ "$existing" = no ]; then
  # An active service with a missing pointer is damaged state, not a fresh install.
  if command -v systemctl >/dev/null 2>&1 && systemctl --user is-active --quiet codex-pocket.service 2>/dev/null; then exit 65; fi
  printf '%s\n' "$want" > "$root/active.new"
  mv -f -- "$root/active.new" "$root/active"
  if [ "$service" = yes ]; then
    for path in "$HOME/.config" "$HOME/.config/systemd" "$HOME/.config/systemd/user"; do
      [ ! -L "$path" ] || exit 62
      mkdir -p -- "$path"
    done
    [ ! -L "$HOME/.config/systemd/user/codex-pocket.service" ] || exit 62
    escaped=$(printf '%s' "$root/launch" | sed 's/\\/\\\\/g;s/"/\\"/g;s/%/%%/g')
    printf '[Unit]\nDescription=Codex Pocket\n[Service]\nExecStart="%s"\nRestart=on-failure\nRestartSec=2\nKillMode=process\n[Install]\nWantedBy=default.target\n' "$escaped" > "$HOME/.config/systemd/user/codex-pocket.service"
    systemctl --user daemon-reload
    systemctl --user enable codex-pocket.service >/dev/null 2>&1
  fi
fi
if ! healthy; then
  if command -v systemctl >/dev/null 2>&1 && systemctl --user is-enabled --quiet codex-pocket.service 2>/dev/null; then
    systemctl --user start codex-pocket.service
  else
    # The selected agent owns an exclusive state lock; a concurrent existing
    # process keeps it. Neither this path nor a health timeout sends a signal.
    nohup "$root/launch" </dev/null >>"$state/host.log" 2>&1 &
  fi
  n=0
  until healthy; do n=$((n+1)); [ "$n" -lt 30 ] || exit 63; sleep 1; done
fi
"$bin/pocket-agent" pair --state "$state" --json </dev/null >/dev/null
cat "$state/pairing-qr.json"
