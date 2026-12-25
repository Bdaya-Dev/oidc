#!/bin/bash
# Tests the self-hosted Mac runner config in tool/ci/self_hosted_mac: the
# cross-runner job lock, the per-runner preference cleanup and the LaunchAgent
# settings. Runs on Linux and macOS with no runner installed: HOME is a temp
# dir and the jobs are dummies.
# Run: bash tool/ci/test_self_hosted_mac.sh
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
src="$here/self_hosted_mac"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fails=0

check() { # description, command...
  local what="$1"
  shift
  if "$@"; then echo "ok   $what"; else echo "FAIL $what"; fails=$((fails + 1)); fi
}
has() { grep -q -- "$2" "$1"; }
lacks() { ! grep -q -- "$2" "$1"; }

fresh_home() {
  export HOME="$tmp/$1"
  mkdir -p "$HOME/actions-runners"
  lock="$HOME/actions-runners/locks/job"
}

# One hook step, run the way the runner runs a hook: its own bash process.
in_runner() { # runner, pid to record, shell code
  RUNNER_NAME="$1" CI_LOCK_PID="$2" GITHUB_REPOSITORY="o/$1" GITHUB_JOB="j-$1" \
    GITHUB_RUN_ID=1 GITHUB_RUN_ATTEMPT=1 CI_LOCK_POLL_S=1 CI_LOCK_LOG_EVERY_S=1 \
    bash -c ". \"$src/lib.sh\"; $3"
}

wait_for() { # file, pattern: up to 20 s
  local i
  for i in $(seq 1 100); do
    grep -q -- "$2" "$1" 2>/dev/null && return 0
    sleep 0.2
  done
  return 1
}

echo "# two overlapping jobs run one after the other"
fresh_home overlap
sleep 60 &
alive=$!
disown
in_runner a "$alive" acquire_lock >"$tmp/a.log" 2>&1
check "first job acquires at once" has "$tmp/a.log" '"action":"acquire","runner":"a","job":"o/a/j-a#1.1","waited_s":0'
in_runner b "$alive" acquire_lock >"$tmp/b.log" 2>&1 &
waiter=$!
check "second job logs that it waits" wait_for "$tmp/b.log" '"action":"wait","runner":"b"'
sleep 2
check "second job has not acquired while the first holds the lock" lacks "$tmp/b.log" '"action":"acquire"'
in_runner b "$alive" release_lock >"$tmp/b-release.log" 2>&1
check "a runner cannot release another runner's lock" test -d "$lock"
in_runner a "$alive" release_lock >>"$tmp/a.log" 2>&1
check "first job logs the release" has "$tmp/a.log" '"action":"release","runner":"a"'
wait "$waiter"
check "second job acquires after the release, with its wait time" \
  grep -qE '"action":"acquire","runner":"b",.*"waited_s":[1-9]' "$tmp/b.log"
if command -v python3 >/dev/null; then
  check "every lock line is JSON with runner, job and waited_s" python3 -c '
import json, sys
lines = [l for f in sys.argv[1:] for l in open(f) if l.startswith("{")]
assert len(lines) >= 4
for l in lines:
    d = json.loads(l)
    assert d["event"] == "runner_lock" and {"action", "runner", "job", "waited_s"} <= d.keys()
' "$tmp/a.log" "$tmp/b.log"
fi

echo "# stale locks are recovered"
fresh_home dead
sleep 0 &
dead=$!
wait "$dead"
in_runner a "$dead" acquire_lock >/dev/null 2>&1
in_runner b "$alive" acquire_lock >"$tmp/dead.log" 2>&1
check "a lock whose job process is gone is taken over" has "$tmp/dead.log" '"reason":"dead_pid"'
check "and the new job owns it" has "$lock/owner" '^runner=b$'

fresh_home old
in_runner a "$alive" acquire_lock >/dev/null 2>&1
sleep 2
CI_LOCK_MAX_AGE_S=1 in_runner b "$alive" acquire_lock >"$tmp/old.log" 2>&1
check "a lock older than the longest job timeout is taken over" has "$tmp/old.log" '"reason":"max_age"'

fresh_home ownerless
mkdir -p "$lock"
touch -t 202001010000 "$lock"
in_runner b "$alive" acquire_lock >"$tmp/ownerless.log" 2>&1
check "an old lock with no owner record is taken over" has "$tmp/ownerless.log" '"reason":"no_owner"'

fresh_home same
in_runner a "$alive" acquire_lock >/dev/null 2>&1
in_runner a "$alive" acquire_lock >"$tmp/same.log" 2>&1
check "a runner takes over its own leftover lock" has "$tmp/same.log" '"reason":"same_runner"'
kill "$alive"

echo "# the hooks take and release the lock"
stubs="$tmp/stubs"
mkdir -p "$stubs"
printf '#!/bin/sh\necho "Filesystem 1G Used Available"\necho "disk 100 1 $FAKE_FREE_GB"\n' >"$stubs/df"
printf '#!/bin/sh\nexit 0\n' >"$stubs/xcrun"
chmod +x "$stubs/df" "$stubs/xcrun"
hook() { # hook script, free GB
  PATH="$stubs:$PATH" FAKE_FREE_GB="$2" RUNNER_NAME=a GITHUB_REPOSITORY=o/r GITHUB_WORKSPACE='' \
    CI_LOCK_POLL_S=1 bash "$src/$1" >>"$tmp/hook.log" 2>&1
}
fresh_home hooks
check "job-started succeeds" hook job-started.sh 100
check "job-started holds the lock" has "$lock/owner" '^runner=a$'
check "job-completed succeeds" hook job-completed.sh 100
check "job-completed releases the lock" test ! -e "$lock"
# The recorded pid must be the Runner.Worker above the hook: it lives exactly as
# long as the job. The dummy worker is a bash whose command line carries the name.
fresh_home worker
worker="$(PATH="$stubs:$PATH" FAKE_FREE_GB=100 RUNNER_NAME=a GITHUB_REPOSITORY=o/r \
  bash -c 'echo "$$"; bash -c "bash \"\$1\"; :" step "$1" >&2; :' Runner.Worker "$src/job-started.sh" 2>>"$tmp/hook.log")"
check "the lock records the job's worker pid" has "$lock/owner" "^pid=$worker\$"
refused() { ! hook job-started.sh 1; }
check "job-started refuses a full disk" refused
check "a refused job does not keep the lock" test ! -e "$lock"

echo "# only oidc jobs delete the oidc example app's preferences"
fresh_home prefs
domain="$HOME/Library/Containers/com.example.myplugin.example/Data/Library/Preferences"
mkdir -p "$domain"
printf '<?xml version="1.0"?><plist version="1.0"><dict><key>k</key><string>v</string></dict></plist>\n' \
  >"$domain/com.example.myplugin.example.plist"
printf '#!/bin/sh\necho "$@" >>"$HOME/defaults.calls"\nrm -f "$2.plist"\n' >"$stubs/defaults"
chmod +x "$stubs/defaults"
prefs() { PATH="$stubs:$PATH" GITHUB_REPOSITORY="$1" bash -c ". \"$src/lib.sh\"; delete_example_prefs" >/dev/null 2>&1; }
if [ -x /usr/bin/python3 ]; then
  prefs Bdaya-Dev/patrol
  check "another repo's job leaves them" test ! -e "$HOME/defaults.calls"
  prefs Bdaya-Dev/oidc
  check "an oidc job deletes them" test -e "$HOME/defaults.calls"
fi

echo "# the LaunchAgent is restarted by launchd"
if command -v python3 >/dev/null; then
  printf '<?xml version="1.0"?><plist version="1.0"><dict><key>Label</key><string>x</string></dict></plist>\n' >"$tmp/agent.plist"
  check "configure_launchagent.py runs" python3 "$src/configure_launchagent.py" "$tmp/agent.plist"
  check "and is idempotent" python3 "$src/configure_launchagent.py" "$tmp/agent.plist"
  check "it sets KeepAlive and ThrottleInterval and keeps the rest" python3 -c '
import plistlib, sys
d = plistlib.load(open(sys.argv[1], "rb"))
assert d == {"Label": "x", "KeepAlive": True, "ThrottleInterval": 30}, d
' "$tmp/agent.plist"
fi

echo "$fails failure(s)"
[ "$fails" -eq 0 ]
