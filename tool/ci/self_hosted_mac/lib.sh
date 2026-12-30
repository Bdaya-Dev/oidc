#!/bin/bash
# Runner hook for the self-hosted Mac, installed at ~/actions-runners/hooks/ and
# wired through the runner's .env (ACTIONS_RUNNER_HOOK_JOB_STARTED/COMPLETED).
# tool/ci/self_hosted_mac/ in the repo is the reviewed copy; keep them in sync.
# Shared helpers for the self-hosted GitHub Actions runner hooks on this Mac.
# Sourced by job-started.sh and job-completed.sh. Never prints secrets: these
# scripts only touch paths, simulator devices and disk usage.

RUNNERS_ROOT="$HOME/actions-runners"
# Free space required at job start: 15 GB the machine always keeps, plus
# about 4 GB a job uses while it runs.
MIN_FREE_GB="${CI_MIN_FREE_GB:-19}"
# Free space the machine always keeps. After a job, a full cleanup runs only
# below this, so the persistent caches survive between jobs; the job-started
# hook cleans up further when it needs to reach MIN_FREE_GB.
KEEP_FREE_GB="${CI_KEEP_FREE_GB:-15}"
# Caps for caches that persist between jobs on purpose.
PUB_CACHE_CAP_GB=6
TOOL_FLUTTER_KEEP=2
# One job at a time across every runner on this Mac: two simulator jobs starve
# each other on 16 GB. A lock older than this is stale even if its pid is alive;
# keep it above the longest job timeout of any workflow that runs here.
LOCK_FILE="$RUNNERS_ROOT/locks/job"
LOCK_MAX_AGE_S="${CI_LOCK_MAX_AGE_S:-7200}"
LOCK_POLL_S="${CI_LOCK_POLL_S:-5}"
LOCK_LOG_EVERY_S="${CI_LOCK_LOG_EVERY_S:-60}"
# A job that can't get the machine in this time fails. A hook can't read the
# job's timeout-minutes, so set this in a runner's .env if its jobs have less.
LOCK_MAX_WAIT_S="${CI_LOCK_MAX_WAIT_S:-3600}"

log() { echo "[runner-hook] $*"; }

free_gb() {
  # Prints 0 when df gives nothing parseable, so the floor fails closed.
  local v
  v="$(df -g /System/Volumes/Data 2>/dev/null | awk 'NR==2 {print $4}')"
  case "$v" in ''|*[!0-9]*) v=0 ;; esac
  echo "$v"
}

size_gb() {
  [ -e "$1" ] || { echo 0; return; }
  du -sg "$1" 2>/dev/null | awk '{print $1}'
}

# The runner instance's own directory, derived from this job's workspace.
runner_dir() {
  case "${GITHUB_WORKSPACE:-}" in
    "$RUNNERS_ROOT"/*/_work/*)
      local rest="${GITHUB_WORKSPACE#"$RUNNERS_ROOT"/}"
      echo "$RUNNERS_ROOT/${rest%%/*}"
      ;;
    *) echo "" ;;
  esac
}

# Who holds the lock: the runner's name and its own directory. Names alone can
# repeat across repositories.
owner_id() { printf '%s@%s' "${RUNNER_NAME:-?}" "$(runner_dir)"; }

job_id() {
  printf '%s/%s#%s.%s' "${GITHUB_REPOSITORY:-?}" "${GITHUB_JOB:-?}" \
    "${GITHUB_RUN_ID:-?}" "${GITHUB_RUN_ATTEMPT:-?}" | tr -d '"\\'
}

is_worker() { # pid
  case "$(ps -ww -o command= -p "$1" 2>/dev/null)" in
    *Runner.Worker*) return 0 ;;
    *) return 1 ;;
  esac
}

# The pid that lives exactly as long as the job: the Runner.Worker above this
# hook. Fails if there is none, since a lock recording any other process could
# be taken over while the job runs.
job_pid() {
  [ -z "${CI_LOCK_PID:-}" ] || { echo "$CI_LOCK_PID"; return; }
  local p="$PPID"
  while [ "${p:-1}" -gt 1 ]; do
    is_worker "$p" && { echo "$p"; return; }
    p="$(ps -o ppid= -p "$p" | tr -d ' ')"
  done
  return 1
}

# One JSON line per lock event. Extra arguments are string key/value pairs.
lock_log() { # action, waited_s, [key value]...
  local action="$1" waited="$2" extra=""
  shift 2
  while [ "$#" -ge 2 ]; do
    extra="$extra,\"$1\":\"$2\""
    shift 2
  done
  printf '{"event":"runner_lock","action":"%s","runner":"%s","job":"%s","waited_s":%d%s}\n' \
    "$action" "${RUNNER_NAME:-?}" "$(job_id)" "$waited" "$extra"
}

# Creates a file that must not exist yet (O_EXCL), so of two callers exactly
# one succeeds: 1 if it is there already, 2 if it was created but not written.
# Not mkdir: uutils mkdir (Ubuntu 26.04) can succeed for both.
claim() { # file, content
  (
    set -C
    exec 9>"$1" || exit 1
    printf '%s' "$2" >&9 || exit 2
  ) 2>/dev/null
}

lock_field() { # name
  [ -f "$LOCK_FILE" ] || return 0
  sed -n "s/^$1=//p" "$LOCK_FILE"
}

# Prints why the current lock can be taken over, or nothing if it is held.
lock_stale_reason() {
  [ -f "$LOCK_FILE" ] || return 0
  if [ -z "$(lock_field acquired_at)" ] || [ -z "$(lock_field pid)" ]; then
    # Another job may be between creating the lock and writing it.
    [ -z "$(find "$LOCK_FILE" -maxdepth 0 -mmin +1 2>/dev/null)" ] || echo no_owner
  elif [ "$(lock_field owner)" = "$(owner_id)" ]; then
    # A runner runs one job at a time, so its own lock is a leftover.
    echo same_runner
  elif ! kill -0 "$(lock_field pid)" 2>/dev/null; then
    echo dead_pid
  elif ! is_worker "$(lock_field pid)"; then
    # The pid was reused, for example after a reboot.
    echo not_worker
  elif [ $(($(date +%s) - $(lock_field acquired_at))) -gt "$LOCK_MAX_AGE_S" ]; then
    echo max_age
  fi
}

# A second lock that makes "check the owner, then remove" one step, so nobody
# removes a lock that was just taken. It is a kernel lock on file descriptor 8:
# a hook that dies frees it, so nothing ever has to remove the file, which
# could hand two waiters the lock at once.
take_reap_lock() {
  { exec 8>>"$LOCK_FILE.reap"; } 2>/dev/null || return 1
  perl -e 'use Fcntl qw(:flock); open(my $f, ">>&=", 8) or exit 2;
    exit(flock($f, LOCK_EX | LOCK_NB) ? 0 : 1)' && return 0
  drop_reap_lock
  return 1
}

drop_reap_lock() { exec 8>&-; }

reap_stale_lock() { # waited_s
  local reason holder
  take_reap_lock || return 1
  reason="$(lock_stale_reason)"
  if [ -n "$reason" ]; then
    holder="$(lock_field runner)"
    rm -f "$LOCK_FILE"
    lock_log steal "$1" reason "$reason" holder "$holder"
  fi
  drop_reap_lock
}

lock_fail() { # action, waited_s, message
  lock_log "$1" "$2" holder "$(lock_field runner)" holder_job "$(lock_field job)"
  echo "::error::runner hook: $3"
  return 1
}

# Blocks until this runner's job holds the machine, or fails: a job never runs
# without the lock. The wait counts against the job's timeout-minutes.
acquire_lock() {
  local start waited pid record rc holder last=-1 broken=0
  start="$(date +%s)"
  if ! mkdir -p "${LOCK_FILE%/*}"; then
    lock_fail error 0 "cannot create ${LOCK_FILE%/*}"
    return 1
  fi
  if ! pid="$(job_pid)"; then
    lock_fail error 0 "no Runner.Worker above this hook to record as the lock's owner"
    return 1
  fi
  while true; do
    waited=$(($(date +%s) - start))
    # Before the claim: a lock freed after the limit is not this job's to take.
    if [ "$waited" -gt 0 ] && [ "$waited" -ge "$LOCK_MAX_WAIT_S" ]; then
      lock_fail timeout "$waited" "gave up after ${waited} s waiting for the job on $(lock_field runner)"
      return 1
    fi
    printf -v record 'owner=%s\nrunner=%s\njob=%s\npid=%s\nacquired_at=%s\nwaited_s=%s\n' \
      "$(owner_id)" "${RUNNER_NAME:-?}" "$(job_id)" "$pid" "$(date +%s)" "$waited"
    rc=0
    claim "$LOCK_FILE" "$record" || rc=$?
    if [ "$rc" -eq 0 ]; then
      lock_log acquire "$waited" pid "$pid"
      return 0
    fi
    if [ "$rc" -ne 1 ]; then
      # Drop what this job half-wrote. Only status 2 proves it created the
      # file; on any other, leave a lock that names another runner.
      holder="$(lock_field owner)"
      if [ "$rc" -eq 2 ] || [ -z "$holder" ] || [ "$holder" = "$(owner_id)" ]; then
        rm -f "$LOCK_FILE"
      fi
      lock_fail error "$waited" "cannot write the lock $LOCK_FILE"
      return 1
    fi
    if [ -f "$LOCK_FILE" ]; then
      broken=0
    else
      # Released between the two checks, unless it keeps happening.
      broken=$((broken + 1))
      if [ -e "$LOCK_FILE" ] || [ "$broken" -ge 3 ]; then
        lock_fail error "$waited" "cannot create the lock $LOCK_FILE"
        return 1
      fi
      sleep 1
      continue
    fi
    if [ -n "$(lock_stale_reason)" ] && reap_stale_lock "$waited"; then
      continue
    fi
    if [ "$last" -lt 0 ] || [ $((waited - last)) -ge "$LOCK_LOG_EVERY_S" ]; then
      last="$waited"
      lock_log wait "$waited" holder "$(lock_field runner)" holder_job "$(lock_field job)"
    fi
    sleep "$LOCK_POLL_S"
  done
}

# Releases the lock only if this runner holds it.
release_lock() {
  [ "$(lock_field owner)" = "$(owner_id)" ] || return 0
  local waited tries=0
  until take_reap_lock; do
    tries=$((tries + 1))
    if [ "$tries" -ge 90 ]; then
      # The next waiter takes it over once this job's worker is gone.
      lock_fail error 0 "could not take $LOCK_FILE.reap to release the lock"
      return 1
    fi
    sleep 1
  done
  if [ "$(lock_field owner)" = "$(owner_id)" ]; then
    waited="$(lock_field waited_s)"
    rm -f "$LOCK_FILE"
    lock_log release "${waited:-0}"
  fi
  drop_reap_lock
}

# Set when a cleanup step failed: the hook finishes cleaning, then fails.
HOOK_FAILED=0

# Simulator devices this runner instance created ("ci-<runner name>__...").
# The "__" delimiter keeps runner "x-1" from matching runner "x-10"'s devices.
delete_ci_simulators() {
  [ -n "${RUNNER_NAME:-}" ] || return 0
  local prefix="ci-${RUNNER_NAME}__" udid state out
  while read -r udid state; do
    [ -n "$udid" ] || continue
    [ "$state" = Shutdown ] || shutdown_simulator "$udid"
    log "deleting CI simulator $udid"
    # A failed delete leaves a device (and any tokens in it) behind, so say so.
    if ! out="$(xcrun simctl delete "$udid" 2>&1)"; then
      echo "::error::runner hook: could not delete CI simulator $udid: $out"
    fi
  done < <(xcrun simctl list devices --json 2>/dev/null |
    /usr/bin/jq -r --arg p "$prefix" '.devices[][] | select(.name | startswith($p)) | "\(.udid) \(.state)"')
}

# simctl exits 149 for a device that is already shut down, which one can become
# after it was listed. Any other failure fails the hook.
shutdown_simulator() { # udid
  local out rc=0 result=error
  out="$(xcrun simctl shutdown "$1" 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] || return 0
  [ "$rc" -ne 149 ] || result=already_shut_down
  printf '{"event":"simulator_shutdown","udid":"%s","exit":%d,"result":"%s"}\n' "$1" "$rc" "$result"
  if [ "$result" = error ]; then
    echo "::error::runner hook: could not shut down CI simulator $1: $out"
    HOOK_FAILED=1
  fi
}

# The example app's sandbox preferences, which hold a macOS test run's tokens.
# The macOS job deletes them itself; this covers a job that died before that.
# Only oidc's jobs touch them: they are not another repository's to delete.
EXAMPLE_PREFS_DOMAIN="$HOME/Library/Containers/com.example.myplugin.example/Data/Library/Preferences/com.example.myplugin.example"
# 0 when the domain's plist holds keys, 1 when it is empty or absent, 2 when it
# can't be read (never treated as empty). `defaults read` can't tell: after a
# delete, cfprefsd leaves an empty plist that still reads back as `{}`.
# Same contract as the plist key checker the macOS job runs, inlined because the hooks must
# not depend on a job's checkout.
example_prefs_state() {
  [ -f "$EXAMPLE_PREFS_DOMAIN.plist" ] || return 1
  /usr/bin/python3 - "$EXAMPLE_PREFS_DOMAIN.plist" <<'PY'
import plistlib, sys
try:
    with open(sys.argv[1], "rb") as f:
        data = plistlib.load(f)
except Exception:
    sys.exit(2)
sys.exit(0 if data else 1)
PY
}
delete_example_prefs() {
  [ "${GITHUB_REPOSITORY:-}" = Bdaya-Dev/oidc ] || return 0
  local rc=0
  example_prefs_state || rc=$?
  if [ "$rc" -eq 2 ]; then
    echo "::error::runner hook: could not read the example app's preferences ($EXAMPLE_PREFS_DOMAIN.plist)"
    return 0
  fi
  [ "$rc" -eq 0 ] || return 0
  defaults delete "$EXAMPLE_PREFS_DOMAIN" 2>/dev/null
  rc=0
  example_prefs_state || rc=$?
  if [ "$rc" -eq 1 ]; then
    log "deleted the example app's preferences"
  else
    echo "::error::runner hook: the example app's preferences still hold keys, or can't be read, after deleting them (state $rc)"
  fi
}

# Xcode DerivedData folders whose workspace lives under this runner's work dir.
delete_ci_derived_data() {
  local rd="$1"
  local dd="$HOME/Library/Developer/Xcode/DerivedData"
  [ -n "$rd" ] && [ -d "$dd" ] || return 0
  local d wp
  for d in "$dd"/*/; do
    [ -f "$d/info.plist" ] || continue
    wp="$(/usr/bin/plutil -extract WorkspacePath raw -o - "$d/info.plist" 2>/dev/null || true)"
    case "$wp" in
      "$rd"/_work/*)
        log "deleting DerivedData ${d%/}"
        rm -rf "${d%/}"
        ;;
    esac
  done
}

# Remove the job's checkout and build output. Guarded so an empty or unexpected
# GITHUB_WORKSPACE can never reach anything outside a runner's _work dir.
delete_workspace() {
  local ws="${GITHUB_WORKSPACE:-}"
  case "$ws" in
    *..*|*/_work/_*) log "workspace '$ws' looks wrong, not removing" ;;
    "$RUNNERS_ROOT"/*/_work/?*)
      if [ -d "$ws" ]; then
        log "removing workspace $ws ($(size_gb "$ws") GB)"
        # chmod first: Flutter/pub can leave read-only files behind.
        chmod -R u+w "$ws" 2>/dev/null || true
        rm -rf "$ws"
      fi
      ;;
    *) log "workspace '$ws' is not under $RUNNERS_ROOT/*/_work, not removing" ;;
  esac
}

# Keep only the newest few Flutter SDKs in the runner's tool cache.
prune_tool_cache() {
  local rd="$1"
  local tc="$rd/_work/_tool/flutter"
  [ -d "$tc" ] || return 0
  ls -1dt "$tc"/*/ 2>/dev/null | tail -n +$((TOOL_FLUTTER_KEEP + 1)) | while read -r old; do
    log "pruning old Flutter SDK ${old%/}"
    chmod -R u+w "$old" 2>/dev/null || true
    rm -rf "${old%/}"
  done
}

# Chrome for Testing builds the macOS job pins; only the newest is kept.
prune_cft_cache() {
  local rd="$1"
  local tc="$rd/_work/_tool/chrome-for-testing"
  [ -d "$tc" ] || return 0
  ls -1dt "$tc"/*/ 2>/dev/null | tail -n +2 | while read -r old; do
    log "pruning old Chrome for Testing ${old%/}"
    rm -rf "${old%/}"
  done
}

# The macOS job's headless browser, if its own cleanup step didn't run. Only
# processes using a profile under this runner's temp dir match.
kill_ci_browsers() {
  local rd="$1"
  [ -n "$rd" ] || return 0
  pkill -f -- "--user-data-dir=$rd/_work/_temp/" 2>/dev/null && log "stopped a leftover CI browser"
  rm -rf "$rd/_work/_temp/cft-profile" 2>/dev/null || true
}

prune_pub_cache() {
  local rd="$1" force="${2:-}"
  local pc="$rd/_cache/pub"
  [ -d "$pc" ] || return 0
  local s
  s="$(size_gb "$pc")"
  if [ -n "$force" ] || [ "$s" -gt "$PUB_CACHE_CAP_GB" ]; then
    log "wiping pub cache $pc ($s GB)"
    chmod -R u+w "$pc" 2>/dev/null || true
    rm -rf "$pc"
    mkdir -p "$pc"
  fi
}

prune_diag() {
  local rd="$1"
  [ -d "$rd/_diag" ] && find "$rd/_diag" -type f -mtime +7 -delete 2>/dev/null || true
}

# Xcode's DTServiceHub runs one helper at a time and writes its pid into
# /var/run/com.apple.dt.instruments.servicehub_*_<uid>.pid. A helper that ends
# without removing the file leaves the pid behind, and once macOS gives that
# number to another program, every new helper finds it alive and quits: iOS
# tests then fail with "The test runner hung before establishing connection".
# The file belongs to root and only its time can be read, but the helper that
# wrote it was launched at that time, and the log names each launch.
SERVICEHUB_DIR="${CI_SERVICEHUB_DIR:-/var/run}"
LOG_BIN="${CI_LOG_BIN:-/usr/bin/log}"

# Prints "<pid> <program>" when the pid file holds a number that another
# program has now. Prints nothing when it is fine or can't be told. Helpers
# start in bursts and only one is in the file, so only the last launch up to
# the write is judged: an earlier one's number, reused, must not refuse jobs.
stale_servicehub_pid() {
  local file written from to pid comm
  for file in "$SERVICEHUB_DIR"/com.apple.dt.instruments.servicehub_*_"$(id -u)".pid; do
    [ -e "$file" ] || continue
    written="$(perl -e 'print((stat $ARGV[0])[9])' "$file")"
    case "$written" in ''|*[!0-9]*) continue ;; esac
    from="$(utc_time $((written - 10)))"
    # The file's time has whole seconds, so the next one is the end.
    to="$(utc_time $((written + 1)))"
    # A query that failed or ran out of time may have printed only part of the
    # launches, so its last line says nothing (the callers set pipefail).
    if ! pid="$(perl -e 'alarm 60; exec @ARGV' "$LOG_BIN" show --style ndjson \
      --start "$from" --end "$to" \
      --predicate 'process == "DTServiceHub" AND eventMessage BEGINSWITH "Spawn launched"' \
      2>/dev/null | /usr/bin/jq -r '.processID // empty' 2>/dev/null | tail -n 1)"; then
      log "the log query for $file failed: can't tell whether its pid is stale" >&2
      continue
    fi
    if [ -z "$pid" ]; then
      # To stderr: stdout is the answer.
      log "no DTServiceHub launch in the log for $file (written $from or later): can't tell whether its pid is stale" >&2
      continue
    fi
    comm="$(ps -o comm= -p "$pid" 2>/dev/null)"
    case "${comm##*/}" in
      ''|DTServiceHub) ;;
      *) echo "$pid ${comm##*/}"; return 0 ;;
    esac
  done
}

utc_time() { # epoch seconds, in the form `log show` takes
  perl -MPOSIX -e 'print strftime("%Y-%m-%d %H:%M:%S+0000", gmtime($ARGV[0]))' "$1"
}

# Whether this job runs tests on an iOS simulator. A hook can't read the job's
# labels: oidc names that job "ios", and Patrol sends only iOS jobs to the Mac.
is_ios_job() {
  [ "${GITHUB_JOB:-}" = ios ] || [ "${GITHUB_REPOSITORY:-}" = Bdaya-Dev/patrol ]
}

# Ends what a job left running: a process whose working directory is under this
# runner's _work and whose parent is gone (launchd adopted it). Nothing else.
kill_orphans() { # runner dir
  local rd="$1" line pid=""
  [ -n "$rd" ] || return 0
  while IFS= read -r line; do
    case "$line" in
      p*) pid="${line#p}" ;;
      n"$rd"/_work/*)
        [ "$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')" = 1 ] || continue
        log "ending leftover process $pid in ${line#n}: $(ps -o comm= -p "$pid" 2>/dev/null)"
        kill "$pid" 2>/dev/null
        ;;
    esac
  # macOS keeps lsof in /usr/sbin, which a runner's PATH may lack.
  done < <(PATH="$PATH:/usr/sbin" lsof -a -d cwd -u "$(id -u)" -F pn 2>/dev/null)
}

# Everything that is safe to throw away, for when the disk is short.
emergency_cleanup() {
  local rd="$1"
  log "free space below ${MIN_FREE_GB} GB, running full CI cleanup"
  delete_ci_simulators
  delete_ci_derived_data "$rd"
  if [ -n "$rd" ]; then
    prune_pub_cache "$rd" force
    TOOL_FLUTTER_KEEP=1 prune_tool_cache "$rd"
    # Checkouts left behind by an interrupted job. Spares the runner's own
    # dirs (_tool, _temp, _actions: this job's actions are already downloaded
    # there) and the current job's repo dir.
    local keep=""
    case "${GITHUB_WORKSPACE:-}" in
      "$rd"/_work/?*) keep="${GITHUB_WORKSPACE#"$rd"/_work/}"; keep="${keep%%/*}" ;;
    esac
    find "$rd/_work" -mindepth 1 -maxdepth 1 ! -name '_*' ! -name "${keep:-_}" -exec rm -rf {} + 2>/dev/null || true
  fi
}
