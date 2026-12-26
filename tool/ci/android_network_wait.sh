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
#                          logcat-android-dump.txt, which the job uploads)
#
# Exit status: 0 validated; 1 not within the limit (an ::error:: line, then the
# routes, the connectivity service's state and the DNS properties); 2 usage
# error.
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

deadline=$((SECONDS + limit))
polls=0
while :; do
  polls=$((polls + 1))
  : > "$work/dumpsys"
  if sh_on_device dumpsys connectivity > "$work/dumpsys" 2> "$work/err" && validated; then
    echo "$emu_id: default network validated after $polls poll(s)"
    exit 0
  fi
  [ "$SECONDS" -lt "$deadline" ] || break
  sleep "$interval"
done

echo "::error title=android-network-not-validated::$emu_id has no validated default network after ${limit}s ($polls polls): the emulator cannot reach the internet, so no test was run"
echo "--- ip route show table all ---"
sh_on_device ip route show table all || echo "(ip route failed)"
echo "--- getprop (dns) ---"
sh_on_device getprop | grep -i dns || echo "(no dns property)"
echo "--- dumpsys connectivity (first 400 lines) ---"
head -n 400 "$work/dumpsys"
cat "$work/err" 2>/dev/null
# The logcat stream starts after this script, so save the buffer here: netd and
# wifi say why there is no network.
log="${NETWORK_WAIT_LOGCAT:-logcat-android-dump.txt}"
if timeout -k 2 60 adb -s "$emu_id" logcat -d -v threadtime > "$log" < /dev/null; then
  echo "--- resolver and wifi lines (last 100; all of logcat is in $log) ---"
  grep -E 'resolv |NetworkMonitor|WifiPickerTracker|WifiClientMode|DhcpClient|IpClient' "$log" | tail -n 100
else
  echo "(logcat -d failed)"
fi
exit 1
