#!/usr/bin/env bash
# What an app's own value or name does to a keyring without a password.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
app="$2"
if [ "$1" = seeded ]; then
  mkdir -p ~/.local/share/keyrings
  chmod 700 ~/.local/share/keyrings
  printf '[keyring]\ndisplay-name=login\nctime=0\nmtime=0\nlock-on-idle=false\nlock-after=false\n' > ~/.local/share/keyrings/login.keyring
  printf login > ~/.local/share/keyrings/default
  chmod 600 ~/.local/share/keyrings/login.keyring ~/.local/share/keyrings/default
  eval "$(printf '' | gnome-keyring-daemon --unlock --components=secrets)"
  export GNOME_KEYRING_CONTROL
  for action in write use repair; do
    sleep 1.1
    ACTION=$action timeout 60 "$app" 2> "$HOME/stderr" | grep '^record: '
    code=${PIPESTATUS[0]}
    grep -m 1 'terminate called after' "$HOME/stderr"
    echo "record: $action, exit code: $code"
    if [ "$action" = use ] && [ "$code" -gt 100 ] && [ -n "${BACKTRACE:-}" ]; then
      ACTION=use timeout 100 gdb -batch -ex run -ex bt "$app" 2>&1 | grep -E '^#[0-9]+ ' | head -30 | cut -c1-200
    fi
  done
  exit
fi
for entry in '["own","plain"]' '["own","a\"b"]' '["own","C:\\x"]' '["own","a\nb"]' '["DOMAIN\\user","plain"]'; do
  echo "== $entry"
  home="$(mktemp -d)"
  mkdir -m 700 "$home/run"
  env -u XDG_DATA_HOME -u XDG_CONFIG_HOME HOME="$home" XDG_RUNTIME_DIR="$home/run" ENTRY="$entry" \
    timeout 300 xvfb-run --auto-servernum dbus-run-session -- bash "$here/broken_entry.sh" seeded "$app"
done
