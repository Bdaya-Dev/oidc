"""Races a self-hosted Mac copy of an Apple job against the hosted one.

The merge queue runs each Apple job as its own workflow run, so either copy can
be cancelled. The hosted copy is dispatched first. When it has not started
within the wait, an eligible group also gets a copy on the self-hosted Mac;
whichever starts first is the verdict and the other is cancelled. A copy has
started once its checkout step began, which on the Mac is after the runner's
job-started hook (disk floor, one job at a time).

The verdict passes only on a clear success of the copy that ran. A test that ran
and failed is never replaced by the other copy.
"""

import json
import os
import signal
import subprocess
import sys
import time
from typing import NamedTuple

POLL_S = 20
# How long the hosted copy may wait before the Mac gets one, unless the repo
# variable OIDC_APPLE_HOSTED_WAIT_MINUTES says otherwise. 300 and more would
# outlast the waiter, so those count as invalid.
WAIT_MINUTES = 20
MAX_WAIT_MINUTES = 300
# Below the waiter job's own limit, so it can still cancel its runs.
TIMEOUT_S = 345 * 60
# The dispatched workflow's `runner` input.
RUNNERS = {"hosted": "hosted", "mac": "self-hosted"}
# When to say in the log that the Mac copy has not been picked up.
MAC_NOTICE_S = 5 * 60
CHECKOUT = "Checkout Code"


class State(NamedTuple):
    started: bool = False
    completed: bool = False
    conclusion: str | None = None
    failed_step: bool = False
    started_at: str = ""


class Result(NamedTuple):
    ok: bool
    winner: str | None
    reason: str
    run_id: int | None = None


def wait_minutes(value):
    text = (value or "").strip()
    if text.isascii() and text.isdigit() and 0 < int(text) <= MAX_WAIT_MINUTES:
        return int(text)
    if text:
        print(f"::warning::OIDC_APPLE_HOSTED_WAIT_MINUTES is {value!a}; "
              f"using {WAIT_MINUTES}")
    return WAIT_MINUTES


def state_of(run, jobs, job_name):
    """One child run's Apple job, from the run and its jobs as the API gives
    them. [job_name] is the start of the job's name."""
    over = run.get("status") == "completed"
    for job in jobs:
        if not job["name"].startswith(job_name):
            continue
        steps = job.get("steps") or []
        began = [s for s in steps if s["name"] == CHECKOUT
                 and s["status"] in ("in_progress", "completed")
                 and s.get("conclusion") != "skipped"]
        done = job["status"] == "completed"
        return State(
            started=bool(began), completed=done,
            conclusion=job.get("conclusion") if done else None,
            failed_step=any(s.get("conclusion") == "failure" for s in steps)
            and bool(began),
            started_at=job.get("started_at") or "")
    # No such job: the run ended without it, which is never a success.
    return State(completed=over,
                 conclusion="missing" if over else None)


def race(api, *, clock, sleep, log, wait_s, timeout_s, mac_allowed, mac_only):
    """Runs one Apple job to a verdict. [api] has dispatch(runner) -> run id,
    state(run_id) -> State and cancel(run_id)."""
    runs = {}
    states = {}
    record = {"event": "apple_queue", "hosted_wait_s": None,
              "hosted_started": False, "mac_dispatched": False}

    def fail(reason):
        return Result(False, None, reason)

    def dispatch(runner):
        run = api.dispatch(runner)
        if not run:
            raise OSError(f"dispatching the {runner} copy returned no run id")
        runs[runner] = run
        if runner == "mac":
            record["mac_dispatched"] = True
        log(f"{runner}: dispatched run {run}")

    def cancel(runner):
        api.cancel(runs[runner])
        log(f"{runner}: cancelled run {runs[runner]}")

    def run():
        start = clock()
        first = "mac" if mac_only and mac_allowed else "hosted"
        dispatch(first)
        winner = None
        mac_tried = first == "mac"
        mac_at = start if mac_tried else None
        noticed = False
        while True:
            for runner, run_id in runs.items():
                states[runner] = api.state(run_id)
            if "hosted" in runs and not record["hosted_started"]:
                record["hosted_wait_s"] = round(clock() - start)
                record["hosted_started"] = states["hosted"].started
            for runner, s in states.items():
                if s.started and (s.failed_step or (
                        s.completed and s.conclusion not in
                        ("success", "cancelled"))):
                    return fail(f"the {runner} copy ran and failed")
            if winner is None:
                started = sorted((r for r in runs if states[r].started),
                                 key=lambda r: states[r].started_at)
                if started:
                    winner = started[0]
                    record["why"] = f"{winner} started first"
                    log(f"{winner}: started first, it decides")
                    # The loser is not read again: what a cancelled job's
                    # cleanup steps do says nothing about the tests.
                    for other in [r for r in runs if r != winner]:
                        if not states[other].completed:
                            cancel(other)
                        del runs[other], states[other]
                    continue
                if "hosted" in runs and states.get("hosted", State()).completed:
                    return fail("the hosted copy ended without running")
                if "mac" in runs and states.get("mac", State()).completed:
                    log("mac: refused the job before it ran (runner hook or "
                        "guard); not using the Mac")
                    del runs["mac"], states["mac"]
                    if not runs:
                        return fail("the Mac refused and there is no hosted copy")
                elif (not mac_tried and mac_allowed
                        and clock() - start >= wait_s):
                    mac_tried, mac_at = True, clock()
                    log(f"hosted has not started after {wait_s // 60} minutes; "
                        "adding a copy on the Mac")
                    try:
                        dispatch("mac")
                    except OSError as e:
                        log(f"::warning::no Mac copy, staying on hosted: {e}")
                if ("mac" in runs and not noticed
                        and clock() - mac_at >= MAC_NOTICE_S):
                    noticed = True
                    log("The Mac has not picked its copy up (offline or busy); "
                        "the hosted copy is still queued")
            else:
                s = states[winner]
                if s.completed:
                    ok = s.conclusion == "success"
                    return Result(ok, winner,
                                  f"{winner} concluded {s.conclusion}",
                                  runs[winner])
            if clock() - start >= timeout_s:
                return fail("timed out")
            sleep(POLL_S)

    result = fail("the waiter was interrupted")
    try:
        result = run()
        return result
    except OSError as e:
        result = fail(f"could not run the job: {e}")
        return result
    finally:
        why = result.reason
        if "why" in record:
            why = f"{record['why']}; {why}"
        record.update(winner=result.winner, ok=result.ok, why=why)
        log(json.dumps(record))
        for runner in runs:
            if not states.get(runner, State()).completed:
                try:
                    cancel(runner)
                except OSError as e:
                    log(f"::error::{runner}: could not cancel run "
                        f"{runs[runner]}: {e}")


class Api:
    """The child runs of one Apple job, through `gh api`. [gh] takes the
    arguments and returns stdout, raising OSError when the call fails."""

    def __init__(self, gh, repo, workflow, ref, job_name, inputs,
                 sleep=time.sleep):
        self.gh, self.repo, self.workflow = gh, repo, workflow
        self.ref, self.job_name, self.inputs = ref, job_name, inputs
        self.sleep = sleep

    def dispatch(self, runner):
        # Never retried: a lost reply could leave a second run behind.
        args = ["-X", "POST",
                f"repos/{self.repo}/actions/workflows/{self.workflow}/dispatches",
                "-f", f"ref={self.ref}", "-F", "return_run_details=true",
                "-f", f"inputs[runner]={RUNNERS[runner]}"]
        for name, value in self.inputs.items():
            args += ["-f", f"inputs[{name}]={value}"]
        try:
            return json.loads(self.gh(args)).get("workflow_run_id")
        except ValueError:
            return None

    def read(self, path):
        for attempt in range(1, 6):
            try:
                return json.loads(self.gh([path]))
            except (OSError, ValueError) as e:
                if attempt == 5:
                    raise OSError(f"reading {path}: {e}") from e
                self.sleep(5 * attempt)

    def state(self, run_id):
        run = self.read(f"repos/{self.repo}/actions/runs/{run_id}")
        jobs = self.read(
            f"repos/{self.repo}/actions/runs/{run_id}/jobs?per_page=100")
        return state_of(run, jobs["jobs"], self.job_name)

    def cancel(self, run_id):
        try:
            self.gh(["-X", "POST",
                     f"repos/{self.repo}/actions/runs/{run_id}/cancel"])
        except OSError:
            run = self.read(f"repos/{self.repo}/actions/runs/{run_id}")
            if run.get("status") != "completed":
                raise


def gh(args):
    r = subprocess.run(["gh", "api", *args], capture_output=True,
                       encoding="utf-8", timeout=60)
    if r.returncode:
        raise OSError(r.stderr.strip())
    return r.stdout


def main():
    env = os.environ
    # A cancelled job gets SIGINT then SIGTERM; both must reach the cleanup.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    api = Api(gh, env["REPO"], env["WORKFLOW"],
              env["REF"].removeprefix("refs/heads/"), env["JOB_NAME"],
              json.loads(env.get("INPUTS") or "{}"))
    switch = env.get("QUEUE_RUNNER", "")

    def log(line):
        print(line, flush=True)
        if line.startswith("{"):
            with open(env["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as f:
                f.write(f"```json\n{line}\n```\n")

    result = race(
        api, clock=time.monotonic, sleep=time.sleep, log=log,
        wait_s=wait_minutes(env.get("WAIT_MINUTES")) * 60, timeout_s=TIMEOUT_S,
        mac_allowed=env.get("MAC_ALLOWED") == "true",
        mac_only=switch == "self-hosted")
    if not result.ok:
        sys.exit(f"::error::{result.reason}")
    with open(env["GITHUB_OUTPUT"], "a", encoding="utf-8") as f:
        f.write(f"run_id={result.run_id}\n")


if __name__ == "__main__":
    main()
