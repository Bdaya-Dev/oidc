#!/bin/bash
# Runner hook for the self-hosted Mac, installed at ~/actions-runners/hooks/ and
# wired through the runner's .env (ACTIONS_RUNNER_HOOK_JOB_STARTED/COMPLETED).
# tool/ci/self_hosted_mac/ in the repo is the reviewed copy; keep them in sync.
# ACTIONS_RUNNER_HOOK_JOB_STARTED: runs before every job on this Mac.
# Waits until no other runner on this Mac is running a job, clears anything a
# previous, interrupted job left behind and refuses to start the job if the data
# volume would drop under the free-space floor.
# The runner starts hooks with `bash -e`. They check the statuses that matter
# themselves; with -e on, one expected failure (simctl shutting down a device
# that is already shut down) ends the hook with its cleanup half done.
set +e
set -uo pipefail
. "$(dirname "$0")/lib.sh"

rd="$(runner_dir)"
log "runner=${RUNNER_NAME:-?} repo=${GITHUB_REPOSITORY:-?} event=${GITHUB_EVENT_NAME:-?} free=$(free_gb) GB"

acquire_lock || exit 1
# A refused job keeps nothing; an accepted one holds the lock until
# job-completed, or until its worker process is gone.
trap '[ $? -eq 0 ] || release_lock' EXIT

# Checked before the cleanup: an iOS job can't run here in this state, and only
# root or a restart can end it.
if is_ios_job; then
  stale="$(stale_servicehub_pid)"
  if [ -n "$stale" ]; then
    echo "::error::Self-hosted Mac: Xcode's DTServiceHub pid file holds ${stale%% *}, which is now ${stale#* }, so the iOS test runner would hang; refusing this job. Remove $SERVICEHUB_DIR/com.apple.dt.instruments.servicehub_*_$(id -u).pid as root, or restart the Mac."
    exit 1
  fi
fi

# Leftovers from a job whose completed hook never ran (crash, reboot, cancel).
delete_ci_simulators
kill_ci_browsers "$rd"
delete_example_prefs

if [ "$(free_gb)" -lt "$MIN_FREE_GB" ]; then
  emergency_cleanup "$rd"
fi

free="$(free_gb)"
if [ "$free" -lt "$MIN_FREE_GB" ]; then
  echo "::error::Self-hosted Mac has only ${free} GB free (floor ${MIN_FREE_GB} GB) after cleanup; refusing to run this job."
  exit 1
fi
[ "$HOOK_FAILED" -eq 0 ] || exit 1
log "ok, ${free} GB free"
