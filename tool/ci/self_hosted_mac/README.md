# Self-hosted Mac runners

The Mac runs one runner per repository, each in `~/actions-runners/<name>`, all
sharing the hooks in `~/actions-runners/hooks`. Only one job runs on the machine
at a time: the other runners' jobs wait in their job-started hook.

## Set up a runner

1. Unpack the [runner release](https://github.com/actions/runner/releases) into
   `~/actions-runners/<name>` and check its SHA-256.
2. `./config.sh --unattended` with the repository URL, a registration token, a
   runner name and a label that is unique to that repository.
3. Copy `job-started.sh`, `job-completed.sh`, `lib.sh` and
   `configure_launchagent.py` from this directory to `~/actions-runners/hooks`.
4. Add to the runner's `.env`, with absolute paths:

   ```
   ACTIONS_RUNNER_HOOK_JOB_STARTED=/Users/<user>/actions-runners/hooks/job-started.sh
   ACTIONS_RUNNER_HOOK_JOB_COMPLETED=/Users/<user>/actions-runners/hooks/job-completed.sh
   CI_MIN_FREE_GB=19
   ```

5. `./svc.sh install`, then
   `python3 ~/actions-runners/hooks/configure_launchagent.py ~/Library/LaunchAgents/actions.runner.<repo>.<name>.plist`,
   then `./svc.sh start`.

To apply the plist settings to a runner that is already running, wait until it
is idle, then run the script, `./svc.sh stop` and `./svc.sh start`.

## Job lock

The lock is the file `~/actions-runners/locks/job`, which names the owner (the
runner's name and directory), job and worker pid. `job.reap` beside it stays in
place: it carries a kernel lock that serialises takeover and release. Each wait, acquire, takeover and release is one
JSON line with `"event":"runner_lock"` in the job log. A lock is taken over when
its pid is gone or is no longer a `Runner.Worker`, when it is older than
`CI_LOCK_MAX_AGE_S` (default 2 hours), or when the same runner starts a new job.

A waiting job's time counts against its `timeout-minutes`. After
`CI_LOCK_MAX_WAIT_S` (default 1 hour) it fails instead of running without the
lock.

Test with `bash tool/ci/test_self_hosted_mac.sh`.
