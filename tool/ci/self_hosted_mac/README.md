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

## Refused iOS jobs

Xcode's DTServiceHub can leave a dead helper's pid in
`/var/run/com.apple.dt.instruments.servicehub_*_<uid>.pid`. Once macOS gives
that number to another program, every iOS test run hangs with "The test runner
hung before establishing connection". The job-started hook refuses iOS jobs in
that state, as long as the Mac's log still has the launch of the helper that
wrote the file (about half a day on 2026-12-30). After that the hook says it
can't tell and lets the job run. To end the state, remove the file as root or
restart the Mac.

The merge queue uses a hosted Mac when this one refuses a job, and when a job
on it ran no test because the runner hung. Patrol's jobs have no such fallback
and fail.

## Leftover processes

After a job, the job-completed hook ends processes whose working directory is
under the runner's `_work` and whose parent is gone.

Test with `bash tool/ci/test_self_hosted_mac.sh`.
