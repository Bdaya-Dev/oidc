#!/bin/bash
# Runner hook for the self-hosted Mac, installed at ~/actions-runners/hooks/ and
# wired through the runner's .env (ACTIONS_RUNNER_HOOK_JOB_STARTED/COMPLETED).
# tool/ci/self_hosted_mac/ in the repo is the reviewed copy; keep them in sync.
# ACTIONS_RUNNER_HOOK_JOB_COMPLETED: runs after every job on this Mac, whatever
# its result. Removes the job's build output so CI never accumulates on disk,
# then lets the next runner's job start.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
trap release_lock EXIT

rd="$(runner_dir)"
before="$(free_gb)"

delete_ci_simulators
kill_ci_browsers "$rd"
delete_example_prefs
delete_ci_derived_data "$rd"
delete_workspace
if [ -n "$rd" ]; then
  prune_tool_cache "$rd"
  prune_cft_cache "$rd"
  prune_pub_cache "$rd"
  prune_diag "$rd"
fi

if [ "$(free_gb)" -lt "$KEEP_FREE_GB" ]; then
  emergency_cleanup "$rd"
fi
log "free space ${before} GB -> $(free_gb) GB"
exit 0
