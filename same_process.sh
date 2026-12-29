#!/usr/bin/env bash
# One app process for each build and keyring. Nothing restarts the daemon.
# The keyring without a password is set up as in the Linux E2E job.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"

daemon() {
  dbus-send --session --print-reply=literal --dest=org.freedesktop.DBus / \
    org.freedesktop.DBus.GetConnectionUnixProcessID string:org.freedesktop.secrets 2>&1 | tr -s ' '
}

if [ "$1" = seeded ]; then
  mkdir -p ~/.local/share/keyrings
  chmod 700 ~/.local/share/keyrings
  printf '[keyring]\ndisplay-name=login\nctime=0\nmtime=0\nlock-on-idle=false\nlock-after=false\n' > ~/.local/share/keyrings/login.keyring
  printf login > ~/.local/share/keyrings/default
  chmod 600 ~/.local/share/keyrings/login.keyring ~/.local/share/keyrings/default
  eval "$(printf '' | gnome-keyring-daemon --unlock --components=secrets)"
  export GNOME_KEYRING_CONTROL
  echo "daemon before the app: $(daemon)"
  "$2/example"
  echo "daemon after the app: $(daemon)"
  exit
fi

bundles="$1"
for build in unfixed fixed; do
  export RESULTS="$here/$build-without.jsonl"
  : > "$RESULTS"
  home="$(mktemp -d)"
  mkdir -m 700 "$home/run"
  env -u XDG_DATA_HOME -u XDG_CONFIG_HOME HOME="$home" XDG_RUNTIME_DIR="$home/run" \
    timeout 300 xvfb-run --auto-servernum dbus-run-session -- bash "$here/same_process.sh" seeded "$bundles/$build"
  export RESULTS="$here/$build-with.jsonl"
  : > "$RESULTS"
  timeout 300 xvfb-run --auto-servernum dbus-run-session -- \
    /usr/bin/python3 "$here/same_process_password.py" "$bundles" "$bundles/$build/example"
done
/usr/bin/python3 "$here/same_process_table.py" "$here"
