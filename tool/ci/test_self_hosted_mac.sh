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
procs=()
cleanup() {
  local p
  for p in "${procs[@]}"; do
    if kill -0 "$p" 2>/dev/null; then kill "$p"; fi
  done
  rm -rf "$tmp"
}
trap cleanup EXIT
fails=0

check() { # description, command...
  local what="$1"
  shift
  if "$@"; then echo "ok   $what"; else echo "FAIL $what"; fails=$((fails + 1)); fi
}
has() { grep -q -- "$2" "$1"; }
lacks() { ! grep -q -- "$2" "$1"; }

# A fake process table, so no test depends on what really is above it (in CI
# that is a real Runner.Worker). Pid $FAKE_WORKER is a worker, the pids in
# $FAKE_OTHERS are other programs, and every other process is a bash whose
# parent is $FAKE_PARENT.
fake="$tmp/fake"
mkdir -p "$fake"
cat >"$fake/ps" <<'PS'
#!/bin/sh
for a in "$@"; do pid="$a"; done
case "$*" in
  *ppid=*) echo "${FAKE_PARENT:-1}" ;;
  *)
    case " $FAKE_WORKERS " in *" $pid "*) echo "/x/bin/Runner.Worker spawnclient" ;; *) echo bash ;; esac
    ;;
esac
PS
chmod +x "$fake/ps"
real_path="$PATH"
export PATH="$fake:$PATH"

fresh_home() {
  export HOME="$tmp/$1"
  mkdir -p "$HOME/actions-runners"
  lock="$HOME/actions-runners/locks/job"
}

# A lock that never gives up must fail the test, not hang it.
bounded() { perl -e 'alarm 30; exec @ARGV' "$@"; }

# One hook step, run the way the runner runs a hook: its own bash process.
in_runner() { # runner, pid to record, shell code
  RUNNER_NAME="$1" CI_LOCK_PID="$2" GITHUB_REPOSITORY="o/$1" GITHUB_JOB="j-$1" \
    GITHUB_RUN_ID=1 GITHUB_RUN_ATTEMPT=1 CI_LOCK_POLL_S=1 CI_LOCK_LOG_EVERY_S=1 \
    perl -e 'alarm 30; exec @ARGV' bash -c ". \"$src/lib.sh\"; $3"
}

# Blocks until the file holds the pattern: how the tests follow another
# process. The deadline only keeps a broken lock from hanging the run.
wait_for() { # file, pattern
  local i
  for i in $(seq 1 600); do
    grep -q -- "$2" "$1" 2>/dev/null && return 0
    /bin/sleep 0.05
  done
  return 1
}

echo "# two overlapping jobs run one after the other"
fresh_home overlap
# A live process that stands for a job's worker.
sleep 300 &
alive=$!
disown
procs+=("$alive")
export FAKE_WORKERS="$alive"
in_runner a "$alive" acquire_lock >"$tmp/a.log" 2>&1
check "first job acquires" has "$tmp/a.log" '"action":"acquire","runner":"a","job":"o/a/j-a#1.1"'
check "without waiting" lacks "$tmp/a.log" '"action":"wait"'
in_runner b "$alive" acquire_lock >"$tmp/b.log" 2>&1 &
waiter=$!
check "second job logs that it waits" wait_for "$tmp/b.log" '"action":"wait","runner":"b"'
check "second job has not acquired while the first holds the lock" lacks "$tmp/b.log" '"action":"acquire"'
in_runner b "$alive" release_lock >"$tmp/b-release.log" 2>&1
check "a runner cannot release another runner's lock" test -f "$lock"
in_runner a "$alive" release_lock >>"$tmp/a.log" 2>&1
check "first job logs the release" has "$tmp/a.log" '"action":"release","runner":"a"'
wait "$waiter"
check "second job acquires after the release, with its wait time" \
  grep -qE '"action":"acquire","runner":"b",.*"waited_s":[0-9]+' "$tmp/b.log"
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
check "and the new job owns it" has "$lock" '^runner=b$'

fresh_home old
in_runner a "$alive" acquire_lock >/dev/null 2>&1
sed 's/^acquired_at=.*/acquired_at=0/' "$lock" >"$lock.old" && mv "$lock.old" "$lock"
in_runner b "$alive" acquire_lock >"$tmp/old.log" 2>&1
check "a lock older than the longest job timeout is taken over" has "$tmp/old.log" '"reason":"max_age"'

fresh_home ownerless
mkdir -p "${lock%/*}"
: >"$lock"
touch -t 202001010000 "$lock"
in_runner b "$alive" acquire_lock >"$tmp/ownerless.log" 2>&1
check "an old lock with no owner record is taken over" has "$tmp/ownerless.log" '"reason":"no_owner"'

fresh_home same
in_runner a "$alive" acquire_lock >/dev/null 2>&1
in_runner a "$alive" acquire_lock >"$tmp/same.log" 2>&1
check "a runner takes over its own leftover lock" has "$tmp/same.log" '"reason":"same_runner"'
fresh_home reused
sleep 300 &
other=$!
disown
procs+=("$other")
in_runner a "$other" acquire_lock >/dev/null 2>&1
in_runner b "$alive" acquire_lock >"$tmp/reused.log" 2>&1
check "a lock whose pid now belongs to another program is taken over" has "$tmp/reused.log" '"reason":"not_worker"'

echo "# two jobs arriving together: exactly one gets the lock"
fresh_home race
for r in a b; do
  in_runner "$r" "$alive" acquire_lock >"$tmp/race-$r.log" 2>&1 &
  procs+=("$!")
done
one_waits() { wait_for "$tmp/race-a.log" '"action":"wait"' || wait_for "$tmp/race-b.log" '"action":"wait"'; }
both_logged() {
  local i
  for i in $(seq 1 600); do
    grep -q '"action":"acquire"' "$tmp/race-a.log" "$tmp/race-b.log" &&
      grep -q '"action":"wait"' "$tmp/race-a.log" "$tmp/race-b.log" && return 0
    /bin/sleep 0.05
  done
  return 1
}
check "one acquires and the other waits" both_logged
check "exactly one of them acquires" \
  test "$(cat "$tmp/race-a.log" "$tmp/race-b.log" | grep -c '"action":"acquire"')" -eq 1
for p in "${procs[@]: -2}"; do kill "$p"; done

# The other job takes the lock between this one finding it free and claiming
# it. The record is built in between (job_id runs tr), so a stub tr plays the
# other job, once.
fresh_home late
late="$tmp/late-bin"
mkdir -p "$late" "${lock%/*}"
cat >"$late/tr" <<TR
#!/bin/sh
[ -e "$tmp/late.done" ] || {
  : >"$tmp/late.done"
  printf 'runner=a\\njob=j\\npid=$alive\\nacquired_at=%s\\nwaited_s=0\\n' "\$(date +%s)" >"$lock"
}
exec $(command -v tr) "\$@"
TR
chmod +x "$late/tr"
PATH="$late:$PATH" CI_LOCK_MAX_WAIT_S=2 in_runner b "$alive" acquire_lock >"$tmp/late.log" 2>&1
check "the job that claims too late does not acquire" lacks "$tmp/late.log" '"action":"acquire"'
check "and the first one keeps the lock" has "$lock" '^runner=a$'

# Ubuntu 26.04's uutils mkdir can succeed for two racing callers, so mkdir
# must not be what makes the lock exclusive.
fresh_home loosemkdir
loose="$tmp/loose"
mkdir -p "$loose"
printf '#!/bin/sh\nexec %s -p "$@"\n' "$(command -v mkdir)" >"$loose/mkdir"
chmod +x "$loose/mkdir"
PATH="$loose:$PATH" in_runner a "$alive" acquire_lock >/dev/null 2>&1
PATH="$loose:$PATH" CI_LOCK_MAX_WAIT_S=2 in_runner b "$alive" acquire_lock >"$tmp/loose.log" 2>&1
check "a mkdir that never fails still gives one job the lock" lacks "$tmp/loose.log" '"action":"acquire"'

# The race above passes a check-then-write claim most of the time. A dangling
# symlink tells the two apart every time: an existence check follows it, O_EXCL
# refuses it.
fresh_home excl
mkdir -p "${lock%/*}"
ln -s "$tmp/excl.target" "$lock"
refuses() { ! in_runner a "$alive" 'claim "$LOCK_FILE" x' && test ! -e "$tmp/excl.target"; }
check "claim creates with O_EXCL, not check-then-write" refuses

# A claim that neither wrote the lock nor lost to another job (its subshell was
# killed, say) must not remove a lock that is someone else's.
fresh_home killed
in_runner a "$alive" acquire_lock >/dev/null 2>&1
CI_LOCK_MAX_WAIT_S=2 in_runner b "$alive" 'claim() { return 137; }; acquire_lock' >"$tmp/killed.log" 2>&1
check "a killed claim leaves another job's lock" has "$lock" '^runner=a$'

# The fake table aside: is_worker must work with this system's real ps.
bash -c 'exec -a Runner.Worker sleep 30' &
real=$!
disown
procs+=("$real")
for i in $(seq 1 600); do
  case "$(PATH="$real_path" ps -ww -o command= -p "$real")" in Runner.Worker*) break ;; esac
  /bin/sleep 0.05
done
check "the real ps names a worker" env PATH="$real_path" bash -c ". \"$src/lib.sh\"; is_worker $real"
check "and not this shell" env PATH="$real_path" bash -c ". \"$src/lib.sh\"; ! is_worker $$"

echo "# a waiter does not remove a stale lock another waiter is removing"
fresh_home reaping
mkdir -p "${lock%/*}"
printf 'runner=a\njob=j\npid=%s\nacquired_at=0\nwaited_s=0\n' "$dead" >"$lock"
# Another waiter holding the reap lock, for as long as it lives. However old the
# file looks, only that process may give the lock up.
hold_reap() {
  rm -f "$tmp/held"
  perl -e 'use Fcntl qw(:flock); open(F, ">>", $ARGV[0]) or die; flock(F, LOCK_EX) or die;
    open(R, ">", $ARGV[1]) or die; close R; sleep 60' "$lock.reap" "$tmp/held" &
  holder=$!
  procs+=("$holder")
  for _ in $(seq 1 600); do [ -e "$tmp/held" ] && break; /bin/sleep 0.05; done
  touch -t 202001010000 "$lock.reap"
}
hold_reap
CI_LOCK_MAX_WAIT_S=3 in_runner b "$alive" acquire_lock >"$tmp/reaping.log" 2>&1
check "the stale lock is left alone while the reap lock is held" has "$lock" '^runner=a$'
check "and nothing is taken over" lacks "$tmp/reaping.log" '"action":"steal"'
kill "$holder"
wait "$holder" 2>/dev/null
CI_LOCK_MAX_WAIT_S=3 in_runner b "$alive" acquire_lock >"$tmp/orphan.log" 2>&1
check "a reap lock whose holder died is free at once" has "$tmp/orphan.log" '"action":"steal"'

echo "# release goes through the same reap lock"
fresh_home release
in_runner a "$alive" acquire_lock >/dev/null 2>&1
hold_reap
# release_lock sleeps only when it finds the reap lock held: a stub sleep tells
# the test that it got there.
napping="$tmp/napping"
mkdir -p "$napping"
printf '#!/bin/sh\necho nap >>"%s"\nexec /bin/sleep 0.05\n' "$tmp/release.naps" >"$napping/sleep"
chmod +x "$napping/sleep"
PATH="$napping:$PATH" in_runner a "$alive" release_lock >"$tmp/release.log" 2>&1 &
releaser=$!
procs+=("$releaser")
check "release finds the reap lock held" wait_for "$tmp/release.naps" nap
check "and has not removed the lock" test -f "$lock"
kill "$holder"
wait "$releaser"
check "then removes the lock" test ! -e "$lock"

echo "# two runners with one name, in different installations"
fresh_home samename
ws() { echo "$HOME/actions-runners/$1/_work/r/r"; }
GITHUB_WORKSPACE="$(ws one)" in_runner mac "$alive" acquire_lock >/dev/null 2>&1
GITHUB_WORKSPACE="$(ws two)" CI_LOCK_MAX_WAIT_S=2 in_runner mac "$alive" acquire_lock >"$tmp/samename.log" 2>&1
check "the second does not take the first's live lock" lacks "$tmp/samename.log" '"action":"acquire"'
GITHUB_WORKSPACE="$(ws two)" in_runner mac "$alive" release_lock >/dev/null 2>&1
check "nor release it" test -f "$lock"
GITHUB_WORKSPACE="$(ws one)" CI_LOCK_MAX_WAIT_S=2 in_runner mac "$alive" acquire_lock >"$tmp/leftover.log" 2>&1
check "the same installation takes its leftover over" has "$tmp/leftover.log" '"reason":"same_runner"'

echo "# a lock freed after the wait limit is not taken"
fresh_home overdue
in_runner a "$alive" acquire_lock >/dev/null 2>&1
overdue="$tmp/overdue-bin"
mkdir -p "$overdue"
printf '#!/bin/sh\n/bin/sleep 3\nrm -f "%s"\n' "$lock" >"$overdue/sleep"
chmod +x "$overdue/sleep"
PATH="$overdue:$PATH" CI_LOCK_MAX_WAIT_S=2 in_runner b "$alive" acquire_lock >"$tmp/overdue.log" 2>&1
check "the overdue waiter does not acquire" lacks "$tmp/overdue.log" '"action":"acquire"'
check "and reports the timeout" has "$tmp/overdue.log" '"action":"timeout"'

echo "# waiting is bounded and never ends in an unprotected job"
fresh_home bounded
in_runner a "$alive" acquire_lock >/dev/null 2>&1
gave_up() { ! CI_LOCK_MAX_WAIT_S=2 in_runner b "$alive" acquire_lock >"$tmp/bounded.log" 2>&1; }
check "acquire fails after the wait limit" gave_up
check "with a JSON timeout line" has "$tmp/bounded.log" '"action":"timeout","runner":"b"'
check "and an error annotation" has "$tmp/bounded.log" '^::error::'
check "the holder keeps the lock" has "$lock" '^runner=a$'

broken() { # log, shell that breaks the lock path
  fresh_home "$1"
  mkdir -p "$HOME/actions-runners/locks"
  eval "$2"
  ! CI_LOCK_MAX_WAIT_S=20 in_runner b "$alive" acquire_lock >"$tmp/$1.log" 2>&1 &&
    grep -q '"action":"error"' "$tmp/$1.log" && grep -q '^::error::' "$tmp/$1.log" &&
    ! grep -q '"action":"wait"' "$tmp/$1.log"
}
check "a lock path that is a directory fails at once" broken isdir 'mkdir "$lock"'
check "a locks dir that is a file fails at once" broken parentfile 'rmdir "${lock%/*}"; : >"${lock%/*}"'
# A full disk: the lock file is created but can't be written.
fresh_home unrecorded
in_runner b "$alive" 'ulimit -f 0; acquire_lock' 2>&1 | cat >"$tmp/unrecorded.log"
check "a lock that can't be written fails" has "$tmp/unrecorded.log" '"action":"error"'
check "and is not left behind" test ! -e "$lock"

echo "# the hooks take and release the lock"
stubs="$tmp/stubs"
mkdir -p "$stubs"
printf '#!/bin/sh\necho "Filesystem 1G Used Available"\necho "disk 100 1 $FAKE_FREE_GB"\n' >"$stubs/df"
printf '#!/bin/sh\nexit 0\n' >"$stubs/xcrun"
chmod +x "$stubs/df" "$stubs/xcrun"
hook() { # hook script, free GB
  PATH="$stubs:$PATH" FAKE_FREE_GB="$2" RUNNER_NAME=a GITHUB_REPOSITORY=o/r GITHUB_WORKSPACE='' \
    CI_LOCK_POLL_S=1 CI_LOCK_PID="$alive" bounded bash -e -o pipefail "$src/$1" >>"$tmp/hook.log" 2>&1
}
fresh_home hooks
check "job-started succeeds" hook job-started.sh 100
check "job-started holds the lock" has "$lock" '^runner=a$'
check "job-completed succeeds" hook job-completed.sh 100
check "job-completed releases the lock" test ! -e "$lock"
orphan_refused() {
  ! FAKE_WORKERS='' PATH="$stubs:$PATH" FAKE_FREE_GB=100 RUNNER_NAME=a GITHUB_REPOSITORY=o/r \
    bounded bash -e -o pipefail "$src/job-started.sh" >>"$tmp/hook.log" 2>&1
}
fresh_home orphan
check "job-started fails when no worker process is above it" orphan_refused
# The recorded pid must be the Runner.Worker above the hook: it lives exactly as
# long as the job. The fake table puts the worker one level up.
fresh_home worker
FAKE_PARENT="$alive" PATH="$stubs:$PATH" FAKE_FREE_GB=100 RUNNER_NAME=a GITHUB_REPOSITORY=o/r \
  bounded bash -e -o pipefail "$src/job-started.sh" >>"$tmp/hook.log" 2>&1
check "the lock records the job's worker pid" has "$lock" "^pid=$alive\$"
refused() { ! hook job-started.sh 1; }
check "job-started refuses a full disk" refused
check "a refused job does not keep the lock" test ! -e "$lock"

# The runner starts hooks with `bash -e -o pipefail`, and simctl exits 149 when
# asked to shut down a device that is already shut down.
echo "# CI simulators are shut down only when running, and then deleted"
sims="$tmp/sims"
mkdir -p "$sims"
cat >"$sims/xcrun" <<'XCRUN'
#!/bin/sh
case "$2" in
  list) echo "{\"devices\":{\"r\":[{\"name\":\"ci-a__1\",\"udid\":\"U1\",\"state\":\"$SIM_STATE\"}]}}" ;;
  shutdown) echo "shutdown $3" >>"$HOME/simctl"; exit "${SIM_SHUTDOWN_RC:-0}" ;;
  delete) echo "delete $3" >>"$HOME/simctl" ;;
esac
XCRUN
chmod +x "$sims/xcrun"
sim_hook() { # case name, hook, state, shutdown exit code
  fresh_home "sim-$1-$2"
  ws="$HOME/actions-runners/r/_work/repo/repo"
  mkdir -p "$ws"
  out="$HOME/hook.log"
  rc=0
  PATH="$sims:$stubs:$PATH" FAKE_FREE_GB=100 RUNNER_NAME=a GITHUB_REPOSITORY=o/r \
    GITHUB_WORKSPACE="$ws" CI_LOCK_PID="$alive" SIM_STATE="$3" SIM_SHUTDOWN_RC="$4" \
    bounded bash -e -o pipefail "$src/$2" >"$out" 2>&1 || rc=$?
}
calls() { test "$(tr '\n' ',' <"$HOME/simctl")" = "$1"; }
if [ -x /usr/bin/jq ]; then
  for h in job-started.sh job-completed.sh; do
    sim_hook off "$h" Shutdown 149
    check "$h succeeds with a simulator already shut down" test "$rc" -eq 0
    check "$h deletes it without shutting it down" calls "delete U1,"
    sim_hook booted "$h" Booted 0
    check "$h succeeds with a booted simulator" test "$rc" -eq 0
    check "$h shuts it down, then deletes it" calls "shutdown U1,delete U1,"
    sim_hook raced "$h" Booted 149
    check "$h accepts 149 for one that shut down meanwhile" test "$rc" -eq 0
    check "$h logs it as JSON" has "$out" '{"event":"simulator_shutdown","udid":"U1","exit":149,"result":"already_shut_down"}'
    sim_hook broken "$h" Booted 1
    check "$h fails on any other shutdown status" test "$rc" -ne 0
    check "$h logs that as JSON" has "$out" '{"event":"simulator_shutdown","udid":"U1","exit":1,"result":"error"}'
    check "$h still deletes the simulator" calls "shutdown U1,delete U1,"
    if [ "$h" = job-completed.sh ]; then
      check "$h still removes the workspace" test ! -e "$ws"
    fi
    check "$h leaves no lock behind after failing" test ! -e "$lock"
  done
else
  echo "FAIL /usr/bin/jq is needed"
  fails=$((fails + 1))
fi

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
  prefs someone/oidc
  check "a lookalike repo's job leaves them" test ! -e "$HOME/defaults.calls"
  prefs Bdaya-Dev/oidc
  check "an oidc job deletes them" test -e "$HOME/defaults.calls"
fi

echo "# an iOS job is refused while another program has the hub helper's number"
hub="$tmp/hub"
mkdir -p "$hub/run" "$hub/bin"
# The log: one launch line per pid in $HUB_PIDS, only for the window that
# holds the pid file's time (1700000000).
cat >"$hub/bin/log" <<'LOG'
#!/bin/sh
case "$*" in
  *"--start 2023-11-14 22:13:10+0000 --end 2023-11-14 22:13:21+0000"*) ;;
  *) exit 0 ;;
esac
for p in $HUB_PIDS; do echo "{\"processID\":$p}"; done
echo '{"count":1,"finished":1}'
exit "${HUB_LOG_RC:-0}"
LOG
# The process table: $HUB_PROCS holds "pid=program" pairs.
cat >"$hub/bin/ps" <<'PS'
#!/bin/sh
for a in "$@"; do pid="$a"; done
case "$*" in
  *comm=*) for p in $HUB_PROCS; do [ "${p%%=*}" = "$pid" ] && echo "${p#*=}"; done; exit 0 ;;
esac
exec "$FAKE_PS" "$@"
PS
chmod +x "$hub/bin/log" "$hub/bin/ps"
pidfile="$hub/run/com.apple.dt.instruments.servicehub_65000_$(id -u).pid"
: >"$pidfile"
perl -e 'utime 1700000000, 1700000000, $ARGV[0] or die' "$pidfile"
hub_job() { # repo, job, pids in the log, process table
  fresh_home hub
  rc=0
  PATH="$hub/bin:$stubs:$PATH" FAKE_PS="$fake/ps" FAKE_FREE_GB=100 RUNNER_NAME=a \
    GITHUB_REPOSITORY="$1" GITHUB_JOB="$2" GITHUB_WORKSPACE='' CI_LOCK_PID="$alive" \
    CI_SERVICEHUB_DIR="$hub/run" CI_LOG_BIN="$hub/bin/log" HUB_PIDS="$3" HUB_PROCS="$4" \
    bounded bash -e -o pipefail "$src/job-started.sh" >"$tmp/hub.log" 2>&1 || rc=$?
}
taken='45208=/System/x/com.apple.fpsd.arcadeservice'
if [ -x /usr/bin/jq ]; then
  hub_job Bdaya-Dev/oidc ios 45208 "$taken"
  check "an oidc iOS job is refused" test "$rc" -ne 0
  check "naming the number and the program" has "$tmp/hub.log" '^::error::.*holds 45208, which is now com.apple.fpsd.arcadeservice'
  check "and keeps no lock" test ! -e "$lock"
  hub_job Bdaya-Dev/patrol test 45208 "$taken"
  check "a Patrol job is refused too" test "$rc" -ne 0
  hub_job Bdaya-Dev/oidc macos 45208 "$taken"
  check "a macOS job runs" test "$rc" -eq 0
  hub_job Bdaya-Dev/oidc ios 45208 ''
  check "a number no process has is fine" test "$rc" -eq 0
  hub_job Bdaya-Dev/oidc ios 45208 '45208=/x/DTServiceHub'
  check "a number a hub has is fine" test "$rc" -eq 0
  hub_job Bdaya-Dev/oidc ios '45208 45209' "$taken"
  check "only the last launch counts: an earlier number reused is fine" test "$rc" -eq 0
  hub_job Bdaya-Dev/oidc ios '45207 45208' "$taken"
  check "and the last one's number reused is refused" test "$rc" -ne 0
  hub_job Bdaya-Dev/oidc ios '' "$taken"
  check "a log with no launch at that time proves nothing" test "$rc" -eq 0
  check "and says so" has "$tmp/hub.log" "no DTServiceHub launch in the log"
  HUB_LOG_RC=1 hub_job Bdaya-Dev/oidc ios 45208 "$taken"
  check "a query that failed part way proves nothing" test "$rc" -eq 0
  check "and says so too" has "$tmp/hub.log" "the log query for .* failed"
  rm "$pidfile"
  hub_job Bdaya-Dev/oidc ios 45208 "$taken"
  check "no pid file is fine" test "$rc" -eq 0
fi

echo "# only orphans under this runner's work dir are ended"
if command -v lsof >/dev/null; then
  fresh_home orphans
  root="$(cd "$HOME" && pwd -P)/actions-runners/r"
  mkdir -p "$root/_work/repo" "$root/bin" "$root/_workother"
  start_in() { # dir; sets $!
    (cd "$1" && exec /bin/sleep 300) &
    disown
    procs+=("$!")
  }
  start_in "$root/_work/repo"; inside=$!
  start_in "$root/bin"; outside=$!
  start_in "$root/_workother"; beside=$!
  cwd_of() { lsof -a -d cwd -p "$1" -F n 2>/dev/null | grep -q "^n$2\$"; }
  for i in $(seq 1 100); do cwd_of "$inside" "$root/_work/repo" && break; /bin/sleep 0.05; done
  orphans() { FAKE_PARENT="$1" bash -c ". \"$src/lib.sh\"; kill_orphans \"$root\"" >"$tmp/orphans.log" 2>&1; }
  gone() { local i; for i in $(seq 1 100); do kill -0 "$1" 2>/dev/null || return 0; /bin/sleep 0.05; done; return 1; }
  orphans 4321
  check "a process whose parent lives is left" kill -0 "$inside"
  orphans 1
  check "an orphan under _work is ended" gone "$inside"
  check "and logged" has "$tmp/orphans.log" "ending leftover process $inside "
  check "an orphan elsewhere in the runner is left" kill -0 "$outside"
  check "and one beside _work" kill -0 "$beside"
else
  echo "FAIL lsof is needed"
  fails=$((fails + 1))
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
  # A write that fails half way must leave the installed plist as it was.
  printf '<?xml version="1.0"?><plist version="1.0"><dict><key>Label</key><string>%04000d</string></dict></plist>\n' 0 >"$tmp/full.plist"
  cp "$tmp/full.plist" "$tmp/full.before"
  full_disk() { ! (trap '' XFSZ; ulimit -f 1; python3 "$src/configure_launchagent.py" "$tmp/full.plist" 2>/dev/null); }
  check "configure_launchagent.py fails when it cannot write" full_disk
  check "and leaves the plist untouched" cmp -s "$tmp/full.plist" "$tmp/full.before"
fi

echo "$fails failure(s)"
[ "$fails" -eq 0 ]
