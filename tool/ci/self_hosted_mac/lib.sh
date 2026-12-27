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
