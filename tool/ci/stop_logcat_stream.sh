#!/usr/bin/env bash
# Stops the `adb logcat -v threadtime` stream that the Android integration
# script starts in the background, and checks that it has really ended.
#
# Usage: stop_logcat_stream.sh
#
# Why a step of its own: the script stops the stream with a trap, but bash
# defers a trap while a foreground child (patrol) runs. When only the script
# gets SIGTERM (a step timeout, a cancel), the trap never runs and the stream
# outlives the step, still writing logcat-android.txt while the scrub step
# reads it.
#
# Environment (optional):
#   LOGCAT_STREAM_PATTERN  extended regex matched against the full command line
#                          (default: the stream this job starts, on any
#                          emulator serial)
#   LOGCAT_STOP_INTERVAL   pause between liveness checks, as `sleep` takes it
#                          (default 0.2; the TERM wait is 50 checks, the KILL
#                          wait 25)
#
# Exit status:
#   0  no stream was running, or every stream matched has ended
#   1  pkill or pgrep failed, or a stream was still alive after SIGKILL
#
# pkill/pgrep status: 0 = matched, 1 = nothing matched, anything else = error.
set -u

interval="${LOGCAT_STOP_INTERVAL:-0.2}"
pattern="${LOGCAT_STREAM_PATTERN:-adb -s emulator-[0-9]+ logcat -v threadtime}"

pkill_rc=0
pkill -f -- "$pattern" || pkill_rc=$?
case "$pkill_rc" in
  0) echo "sent SIGTERM to the logcat stream" ;;
  1)
    echo "no logcat stream was running"
    exit 0
    ;;
  *)
    echo "::error::pkill failed with exit $pkill_rc while stopping the logcat stream"
    exit 1
    ;;
esac

# Wait up to 10 s for the stream to end, then SIGKILL it and wait up to 5 s
# more. pgrep: 0 = still running, 1 = gone, anything else = error.
for phase in term kill; do
  if [ "$phase" = "kill" ]; then
    kill_rc=0
    pkill -KILL -f -- "$pattern" || kill_rc=$?
    if [ "$kill_rc" -gt 1 ]; then
      echo "::error::pkill -KILL failed with exit $kill_rc"
      exit 1
    fi
    tries=25
  else
    tries=50
  fi
  while [ "$tries" -gt 0 ]; do
    pgrep_rc=0
    pgrep -f -- "$pattern" > /dev/null || pgrep_rc=$?
    if [ "$pgrep_rc" -eq 1 ]; then
      echo "logcat stream stopped ($phase)"
      exit 0
    fi
    if [ "$pgrep_rc" -ne 0 ]; then
      echo "::error::pgrep failed with exit $pgrep_rc while checking the logcat stream"
      exit 1
    fi
    tries=$((tries - 1))
    sleep "$interval"
  done
done

echo "::error::the logcat stream is still running after SIGKILL; logcat-android.txt may still be written to"
exit 1
