#!/usr/bin/env bash
# Runs a command; if it is still running after WATCHDOG_SECONDS (900), records
# what the host and the emulator are doing, then kills it. Diagnostics only:
# nothing is retried.
#
# Usage: android_patrol_watchdog.sh EMU_ID DIR -- COMMAND...
#
# Jobs have hung in Gradle's install step until the 25 minute step timeout,
# with no APK on the device and nothing saying which side stopped answering.
#
# Every adb call is limited to WATCHDOG_ADB_SECONDS (20). Command lines are
# recorded for adb only: Gradle's and patrol's carry --dart-define values.
#
# Exit status: the command's own; 124 when it was killed; 2 usage error.

set -u

if [ "$#" -lt 4 ] || [ "$3" != "--" ]; then
  echo "usage: android_patrol_watchdog.sh EMU_ID DIR -- COMMAND..." >&2
  exit 2
fi
emu_id="$1"
out="$2"
shift 3
limit="${WATCHDOG_SECONDS:-900}"
adb_limit="${WATCHDOG_ADB_SECONDS:-20}"

# Its own process group, so the whole tree can be killed.
set -m
"$@" &
pid=$!
set +m
trap 'kill -KILL -- "-$pid" 2>/dev/null' EXIT

deadline=$((SECONDS + limit))
while kill -0 "$pid" 2>/dev/null; do
  if [ "$SECONDS" -ge "$deadline" ]; then
    break
  fi
  sleep 1
done
if ! kill -0 "$pid" 2>/dev/null; then
  wait "$pid"
  status=$?
  trap - EXIT
  exit "$status"
fi

echo "still running after ${limit}s; recording its state in $out"
mkdir -p "$out"

# $1 the file, the rest the adb arguments. Returns 1 when adb did not answer.
probe() {
  local file="$out/$1" rc
  shift
  timeout -k 2 "$adb_limit" adb "$@" > "$file" 2>&1 < /dev/null
  rc=$?
  [ "$rc" -eq 0 ] || echo "(adb exit $rc)" >> "$file"
  echo "--- adb $* (first 40 lines) ---"
  head -n 40 "$file"
  return "$rc"
}

answer() {
  if probe "$@"; then echo ok; else echo unanswered; fi
}

# The host first: the probes below start adb clients of their own.
ps -eo pid,ppid,etimes,stat,comm --forest > "$out/host-processes.txt" 2>&1
ps -eo pid,comm,args 2>/dev/null | awk '$2 == "adb"' > "$out/host-adb.txt"
echo "--- host adb commands ---"
cat "$out/host-adb.txt"
# Thread stacks show where Gradle and the test platform are blocked.
if command -v jps > /dev/null && command -v jstack > /dev/null; then
  for java_pid in $(timeout -k 2 20 jps -q); do
    timeout -k 2 20 jstack "$java_pid" > "$out/jstack-$java_pid.txt" 2>&1 ||
      echo "(jstack failed)" >> "$out/jstack-$java_pid.txt"
  done
fi

probe adb-devices.txt devices -l
# Three separate results: the shell itself, then two binder round trips.
answer guest-ps.txt -s "$emu_id" shell ps -A > "$out/answer"
guest_shell="$(tail -n 1 "$out/answer")"
cat "$out/answer"
answer pm-packages.txt -s "$emu_id" shell pm list packages > "$out/answer"
package_service="$(tail -n 1 "$out/answer")"
cat "$out/answer"
answer service-list.txt -s "$emu_id" shell service list > "$out/answer"
service_manager="$(tail -n 1 "$out/answer")"
cat "$out/answer"
rm -f "$out/answer"
probe dumpsys-activity.txt -s "$emu_id" shell dumpsys activity processes
mkdir -p "$out/anr"
probe anr-pull.txt -s "$emu_id" pull /data/anr "$out/anr"

kill -TERM -- "-$pid" 2>/dev/null
sleep 2
kill -KILL -- "-$pid" 2>/dev/null
wait "$pid" 2>/dev/null
trap - EXIT

echo "OIDC_E2E_EVENT {\"schema\":\"oidc.e2e_event/1\",\"type\":\"android_test_hang\",\"limit_seconds\":$limit,\"guest_shell\":\"$guest_shell\",\"package_service\":\"$package_service\",\"service_manager\":\"$service_manager\"}"
echo "::error title=android-test-hang::the test run was still going after ${limit}s and was killed (guest shell $guest_shell, package service $package_service, service manager $service_manager); see $out in the diagnostics artifact"
exit 124
