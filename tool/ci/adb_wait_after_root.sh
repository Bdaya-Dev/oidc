#!/usr/bin/env bash
# Runs `adb root` on one emulator, then waits until adbd serves commands again.
#
# Usage: adb_wait_after_root.sh EMU_ID
#
# Environment (all optional):
#   ADB_WAIT_SECONDS   wall-clock limit for the wait (default 90)
#   ADB_WAIT_INTERVAL  pause between polls, as `sleep` takes it (default 1)
#
# Exit status:
#   0  adbd answered `getprop sys.boot_completed` with 1 after the restart
#   1  adbd did not answer within the limit (an ::error:: line says why)
#   2  usage error, or no `adb` on PATH
#
# `adb root` restarts adbd, so the device goes offline for a moment. Without a
# wait, the next adb command runs against an offline device and a `set -e`
# script dies before any test runs (2 of 6 stock jobs in run 51081704049).
# Polling a shell round trip, not `adb wait-for-device`, proves adbd serves
# commands again, and it cannot return before adbd has gone down.
#
# The limit is wall-clock ($SECONDS), not a try count: a hung `adb shell` is
# cut off after 10 s per try, so the poll ends by about limit + 11 s however
# the tries behave. Output goes to files, not a pipe, so a hung adb child that
# outlives `timeout` cannot keep a pipe open and block the read.
#
# A failing `adb root` is a warning, not an error: images that refuse root keep
# adbd running, and the poll then returns at once.
set -u

if [ "$#" -ne 1 ] || [ -z "$1" ]; then
  echo "usage: adb_wait_after_root.sh EMU_ID" >&2
  exit 2
fi
emu_id="$1"
limit="${ADB_WAIT_SECONDS:-90}"
interval="${ADB_WAIT_INTERVAL:-1}"

if ! command -v adb >/dev/null 2>&1; then
  echo "::error::adb is not on PATH; cannot wait for $emu_id after adb root"
  exit 2
fi

work="$(mktemp -d)" || { echo "::error::could not create a temp directory"; exit 2; }
trap 'rm -rf "$work"' EXIT

root_rc=0
timeout -k 2 20 adb -s "$emu_id" root > "$work/root.out" 2> "$work/root.err" < /dev/null || root_rc=$?
if [ "$root_rc" -ne 0 ]; then
  echo "::warning::adb root on $emu_id exited $root_rc: $(tr '\r\n' '  ' < "$work/root.err")"
fi

last_rc=0
polls=0
deadline=$((SECONDS + limit))
# $SECONDS counts whole seconds, so poll while it is still `<=` the deadline.
# That waits at least the limit; `<` would give up to 1 s early.
while [ "$SECONDS" -le "$deadline" ]; do
  polls=$((polls + 1))
  : > "$work/boot.out"
  : > "$work/boot.err"
  last_rc=0
  timeout -k 2 10 adb -s "$emu_id" shell getprop sys.boot_completed > "$work/boot.out" 2> "$work/boot.err" < /dev/null || last_rc=$?
  # Offline or hung: the file stays empty (or the status is non-zero) and the
  # loop tries again until the deadline.
  if [ "$last_rc" -eq 0 ] && [ "$(tr -d '[:space:]' < "$work/boot.out")" = "1" ]; then
    echo "adbd on $emu_id answered after $polls poll(s)"
    exit 0
  fi
  sleep "$interval"
done

echo "::error::$emu_id did not answer adb shell within ${limit}s after adb root ($polls polls; last adb exit $last_rc, stderr: '$(tr '\r\n' '  ' < "$work/boot.err")', stdout: '$(tr -d '\r' < "$work/boot.out" | tr '\n' ' ')')"
exit 1
