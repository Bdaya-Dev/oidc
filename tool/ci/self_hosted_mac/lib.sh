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
LOCK_DIR="$RUNNERS_ROOT/locks/job"
LOCK_MAX_AGE_S="${CI_LOCK_MAX_AGE_S:-7200}"
LOCK_POLL_S="${CI_LOCK_POLL_S:-5}"
LOCK_LOG_EVERY_S="${CI_LOCK_LOG_EVERY_S:-60}"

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

job_id() {
  printf '%s/%s#%s.%s' "${GITHUB_REPOSITORY:-?}" "${GITHUB_JOB:-?}" \
    "${GITHUB_RUN_ID:-?}" "${GITHUB_RUN_ATTEMPT:-?}" | tr -d '"\\'
}

# The pid that lives exactly as long as the job: the Runner.Worker above this
# hook. Falls back to the hook's parent.
job_pid() {
  [ -z "${CI_LOCK_PID:-}" ] || { echo "$CI_LOCK_PID"; return; }
  local p="$PPID"
  while [ "${p:-1}" -gt 1 ]; do
    case "$(ps -o command= -p "$p")" in
      *Runner.Worker*) echo "$p"; return ;;
    esac
    p="$(ps -o ppid= -p "$p" | tr -d ' ')"
  done
  echo "$PPID"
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

lock_field() { # name
  [ -f "$LOCK_DIR/owner" ] || return 0
  sed -n "s/^$1=//p" "$LOCK_DIR/owner"
}

# Prints why the current lock can be taken over, or nothing if it is held.
lock_stale_reason() {
  [ -d "$LOCK_DIR" ] || return 0
  if [ ! -f "$LOCK_DIR/owner" ]; then
    # Another job may be between creating the lock and recording itself.
    [ -z "$(find "$LOCK_DIR" -maxdepth 0 -mmin +1 2>/dev/null)" ] || echo no_owner
  elif [ "$(lock_field runner)" = "${RUNNER_NAME:-?}" ]; then
    # A runner runs one job at a time, so its own lock is a leftover.
    echo same_runner
  elif ! kill -0 "$(lock_field pid)" 2>/dev/null; then
    echo dead_pid
  elif [ $(($(date +%s) - $(lock_field acquired_at))) -gt "$LOCK_MAX_AGE_S" ]; then
    echo max_age
  fi
}

# Removes a stale lock. A second lock makes the check and the removal one step,
# so two waiters can't both remove and then delete a lock just taken.
reap_stale_lock() { # waited_s
  local reap="$LOCK_DIR.reap" reason holder
  if ! mkdir "$reap" 2>/dev/null; then
    [ -z "$(find "$reap" -maxdepth 0 -mmin +1 2>/dev/null)" ] || rmdir "$reap"
    sleep 1
    return
  fi
  reason="$(lock_stale_reason)"
  if [ -n "$reason" ]; then
    holder="$(lock_field runner)"
    rm -rf "$LOCK_DIR"
    lock_log steal "$1" reason "$reason" holder "$holder"
  fi
  rmdir "$reap"
}

# Blocks until this runner's job holds the machine. The wait counts against the
# job's timeout-minutes.
acquire_lock() {
  local start waited last=-1
  start="$(date +%s)"
  mkdir -p "${LOCK_DIR%/*}"
  while true; do
    waited=$(($(date +%s) - start))
    if mkdir "$LOCK_DIR" 2>/dev/null; then
      printf 'runner=%s\njob=%s\npid=%s\nacquired_at=%s\nwaited_s=%s\n' \
        "${RUNNER_NAME:-?}" "$(job_id)" "$(job_pid)" "$(date +%s)" "$waited" \
        >"$LOCK_DIR/owner.tmp"
      mv "$LOCK_DIR/owner.tmp" "$LOCK_DIR/owner"
      lock_log acquire "$waited"
      return 0
    fi
    if [ ! -d "$LOCK_DIR" ] && [ ! -w "${LOCK_DIR%/*}" ]; then
      echo "::error::runner hook: cannot create $LOCK_DIR"
      return 1
    fi
    if [ -n "$(lock_stale_reason)" ]; then
      reap_stale_lock "$waited"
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
  [ "$(lock_field runner)" = "${RUNNER_NAME:-?}" ] || return 0
  local waited
  waited="$(lock_field waited_s)"
  rm -rf "$LOCK_DIR"
  lock_log release "${waited:-0}"
}

# Simulator devices this runner instance created ("ci-<runner name>__...").
# The "__" delimiter keeps runner "x-1" from matching runner "x-10"'s devices.
delete_ci_simulators() {
  [ -n "${RUNNER_NAME:-}" ] || return 0
  local prefix="ci-${RUNNER_NAME}__"
  xcrun simctl list devices --json 2>/dev/null |
    /usr/bin/jq -r --arg p "$prefix" '.devices[][] | select(.name | startswith($p)) | .udid' |
    while read -r udid; do
      [ -n "$udid" ] || continue
      log "deleting CI simulator $udid"
      # Shutting down an already-shut-down device fails harmlessly; a failed
      # delete leaves a device (and any tokens in it) behind, so say so.
      xcrun simctl shutdown "$udid" >/dev/null 2>&1
      if ! out="$(xcrun simctl delete "$udid" 2>&1)"; then
        echo "::error::runner hook: could not delete CI simulator $udid: $out"
      fi
    done
}

# The example app's sandbox preferences, which hold a macOS test run's tokens.
# The macOS job deletes them itself; this covers a job that died before that.
# Only oidc's jobs touch them: they are not another repository's to delete.
EXAMPLE_PREFS_DOMAIN="$HOME/Library/Containers/com.example.myplugin.example/Data/Library/Preferences/com.example.myplugin.example"
# 0 when the domain's plist holds keys, 1 when it is empty or absent, 2 when it
# can't be read (never treated as empty). `defaults read` can't tell: after a
# delete, cfprefsd leaves an empty plist that still reads back as `{}`.
# Same contract as tool/ci/plist_has_keys.py, inlined because the hooks must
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
  case "${GITHUB_REPOSITORY:-}" in */oidc) ;; *) return 0 ;; esac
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
