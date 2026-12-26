#!/usr/bin/env bash
# Waits until the emulator's default network is VALIDATED, Android's own
# verdict that it reaches the internet. An emulator can boot with wifi
# connected and no internet for the whole job (run 51846267034), and every
# test that needs the conformance suite then fails on a host lookup.
#
# Usage: android_network_wait.sh EMU_ID
#
# Environment (all optional):
#   NETWORK_WAIT_SECONDS   wall-clock limit for the wait (default 120)
#   NETWORK_WAIT_INTERVAL  pause between polls, as `sleep` takes it (default 2)
#   NETWORK_WAIT_LOGCAT    file a timeout saves the logcat to (default
#                          logcat-android-network.txt, which the job uploads)
#
# On the first timeout it prints the routes, DNS properties and connectivity
# state, saves the logcat, resets wifi once (`svc wifi`) and waits again. Each
# reset is one OIDC_E2E_EVENT network_recovery line.
#
# Exit status: 0 validated (with a ::warning:: if only after the reset); 1 not
# even after the reset (an ::error:: line and the state again); 2 usage error.
set -u

if [ "$#" -ne 1 ] || [ -z "$1" ]; then
  echo "usage: android_network_wait.sh EMU_ID" >&2
  exit 2
fi
emu_id="$1"
limit="${NETWORK_WAIT_SECONDS:-120}"
interval="${NETWORK_WAIT_INTERVAL:-2}"

sh_on_device() {
  timeout -k 2 20 adb -s "$emu_id" shell "$@" < /dev/null
}

work="$(mktemp -d)" || { echo "::error::could not create a temp directory"; exit 2; }
trap 'rm -rf "$work"' EXIT

# 0 when the default network's capabilities list VALIDATED.
validated() {
  local id
  id="$(sed -n 's/^Active default network: *\([0-9][0-9]*\).*/\1/p' "$work/dumpsys" | head -n 1)"
  [ -n "$id" ] || return 1
  # The capabilities are an &-separated list; VALIDATED must be a whole entry.
  grep -F "NetworkAgentInfo{network{$id}" "$work/dumpsys" |
    sed -n 's/.* Capabilities: \([A-Z0-9_&]*\).*/\&\1\&/p' |
    grep -qF '&VALIDATED&'
}

# Polls until validated or the limit passes; sets `polls`.
wait_for_network() {
  deadline=$((SECONDS + limit))
  polls=0
  while :; do
    polls=$((polls + 1))
    : > "$work/dumpsys"
    if sh_on_device dumpsys connectivity > "$work/dumpsys" 2> "$work/err" && validated; then
      return 0
    fi
    [ "$SECONDS" -lt "$deadline" ] || return 1
    sleep "$interval"
  done
}

# Everything that says why there is no network. $1 names the logcat file.
diagnose() {
  echo "--- ip route show table all ---"
  sh_on_device ip route show table all || echo "(ip route failed)"
  echo "--- getprop (dns) ---"
  sh_on_device getprop | grep -i dns || echo "(no dns property)"
  echo "--- dumpsys connectivity (first 400 lines) ---"
  head -n 400 "$work/dumpsys"
  cat "$work/err" 2>/dev/null
  # The logcat stream starts after this script, so save the buffer here: netd
  # and wifi say why there is no network.
  if timeout -k 2 60 adb -s "$emu_id" logcat -d -v threadtime > "$1" < /dev/null; then
    echo "--- resolver and wifi lines (last 100; all of logcat is in $1) ---"
    grep -E 'resolv |NetworkMonitor|WifiPickerTracker|WifiClientMode|DhcpClient|IpClient' "$1" | tail -n 100
  else
    echo "(logcat -d failed)"
  fi
}

# One line per recovery attempt, so they are counted and not hidden.
report_recovery() {
  local event="{\"schema\":\"oidc.e2e_event/1\",\"type\":\"network_recovery\",\"network_recovery\":\"$1\",\"method\":\"svc_wifi_toggle\"}"
  echo "OIDC_E2E_EVENT $event"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    echo "Android network recovery on $emu_id: $1 (svc wifi toggle)" >> "$GITHUB_STEP_SUMMARY"
  fi
}

if wait_for_network; then
  echo "$emu_id: default network validated after $polls poll(s)"
  exit 0
fi

# The logcat names are not the end-of-run dump's, which would overwrite them.
log="${NETWORK_WAIT_LOGCAT:-logcat-android-network.txt}"
echo "$emu_id has no validated default network after ${limit}s; its state:"
diagnose "$log"
echo "--- resetting wifi once ---"
sh_on_device svc wifi disable || echo "(svc wifi disable failed)"
sleep "$interval"
sh_on_device svc wifi enable || echo "(svc wifi enable failed)"

if wait_for_network; then
  report_recovery ok
  echo "::warning title=android-network-recovered::$emu_id reached the internet only after its wifi was reset"
  exit 0
fi
report_recovery failed
echo "::error title=android-network-not-validated::$emu_id has no validated default network after ${limit}s, nor in ${limit}s more after a wifi reset: the emulator cannot reach the internet, so no test was run"
diagnose "$log.after-reset"
exit 1
