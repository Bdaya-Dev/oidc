"""Races a self-hosted Mac copy of an Apple job against the hosted one.

The merge queue runs each Apple job as its own workflow run, so either copy can
be cancelled. The hosted copy is dispatched first. When it has not started
within the wait, an eligible group also gets a copy on the self-hosted Mac;
whichever starts first is the verdict and the other is cancelled. A copy has
started once its checkout step began, which on the Mac is after the runner's
job-started hook (disk floor, one job at a time).

A hosted copy that ends without starting (GitHub gave up on it) is dispatched
again. An eligible group gets its Mac copy at the first give-up, and fails at
the second unless that copy is running. A group that may not use the Mac gets
HOSTED_ONLY_TRIES hosted copies.

A Mac copy whose test runner hung before any test started ran nothing: the job
says so in a step of its own (HUNG_STEP), and it counts like a job the Mac
refused. The Mac is not asked again, and a hosted copy is dispatched.

The verdict passes only on a clear success of the copy that ran, on this run's
own commit. A test that ran and failed is never replaced by the other copy.
"""

import json
import os
import re
import signal
import subprocess
import sys
import time
from typing import NamedTuple

# Every waiter spends from the repository's 1,000 GITHUB_TOKEN requests an hour:
# one a poll for each copy.
POLL_S = 60
# The longest a rate limit is waited out: the primary one resets hourly.
MAX_BACKOFF_S = 3600
# How long the hosted copy may wait before the Mac gets one, unless the repo
# variable OIDC_APPLE_HOSTED_WAIT_MINUTES says otherwise. 300 and more would
# outlast the waiter, so those count as invalid.
WAIT_MINUTES = 20
MAX_WAIT_MINUTES = 300
# Below the waiter job's own limit, so it can still cancel its runs.
TIMEOUT_S = 345 * 60
# Hosted copies dispatched before the job fails. GitHub ends a job no hosted Mac
# took, 18 to 38 minutes after creating it in the jobs measured, and arm64 Macs
# are short: since 2026-12-27 about 3 in 10 of our jobs ended that way. A group
# that may not use the self-hosted Mac has nothing else to try, and 5 such tries
# fit within TIMEOUT_S.
HOSTED_ONLY_TRIES = 5
# With the Mac as the other way to run, one repeat is enough.
TRIES_WITH_MAC = 2
# The dispatched workflow's `runner` input.
RUNNERS = {"hosted": "hosted", "mac": "self-hosted"}
# When to say in the log that the Mac copy has not been picked up.
MAC_NOTICE_S = 5 * 60
CHECKOUT = "Checkout Code"
# The iOS job runs this step only when its result bundle shows that hang.
HUNG_STEP = "Test runner hung before any test"


class State(NamedTuple):
    started: bool = False
    completed: bool = False
    conclusion: str | None = None
    failed_step: bool = False
    started_at: str = ""
    runner_hung: bool = False


class GhError(OSError):
    """A failed API call; [wait] is how long a rate limit asks for."""

    def __init__(self, message, wait=None):
        super().__init__(message)
        self.wait = wait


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
            started_at=job.get("started_at") or "",
            runner_hung=any(s["name"] == HUNG_STEP
                            and s.get("conclusion") == "success"
                            for s in steps))
    # No such job: the run ended without it, which is never a success.
    return State(completed=over,
                 conclusion="missing" if over else None)


def race(api, *, clock, sleep, log, wait_s, timeout_s, mac_allowed, mac_only):
    """Runs one Apple job to a verdict. [api] has dispatch(runner) -> run id,
    state(run_id) -> State and cancel(run_id)."""
    runs = {}
    states = {}
    # Losing copies whose cancel failed, run id -> runner, for the cleanup to
    # try again. By run id: a runner can have a second copy later.
    uncancelled = {}
    record = {"event": "apple_queue", "hosted_wait_s": None,
              "hosted_started": False, "hosted_tries": 0,
              "mac_dispatched": False}
    tries = TRIES_WITH_MAC if mac_allowed else HOSTED_ONLY_TRIES

    def fail(reason):
        return Result(False, None, reason)

    def dispatch(runner):
        if runner == "hosted":
            record["hosted_tries"] += 1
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
        nonlocal tries
        start = clock()
        first = "mac" if mac_only and mac_allowed else "hosted"
        dispatch(first)
        winner = None
        mac_tried = first == "mac"
        mac_at = start if mac_tried else None
        noticed = False

        def add_mac(why):
            nonlocal mac_tried, mac_at
            mac_tried, mac_at = True, clock()
            log(f"{why}; adding a copy on the Mac")
            try:
                dispatch("mac")
            except OSError as e:
                log(f"::warning::no Mac copy, staying on hosted: {e}")

        def decides(runner, why):
            record["why"] = why
            # The loser is not read again: what a cancelled job's cleanup steps
            # do says nothing about the tests.
            for other in [r for r in runs if r != runner]:
                if not states[other].completed:
                    try:
                        cancel(other)
                    except OSError as e:
                        # The deciding copy is unaffected: keep waiting for it.
                        log(f"::warning::{other}: could not cancel run "
                            f"{runs[other]}, trying again at the end: {e}")
                        uncancelled[runs[other]] = other
                del runs[other], states[other]

        while True:
            for runner, run_id in runs.items():
                states[runner] = api.state(run_id)
            # From the first dispatch, a repeated one included.
            if "hosted" in runs and not record["hosted_started"]:
                record["hosted_wait_s"] = round(clock() - start)
                record["hosted_started"] = states["hosted"].started
            broken = [r for r, s in states.items() if s.started and (
                s.failed_step or (s.completed and s.conclusion not in
                                  ("success", "cancelled")))]
            if broken and winner not in broken:
                winner = broken[0]
                log(f"{winner}: ran and failed; letting it finish")
                decides(winner, f"{winner} ran and failed")
            if winner is None:
                started = sorted((r for r in runs if states[r].started),
                                 key=lambda r: states[r].started_at)
                if started:
                    winner = started[0]
                    log(f"{winner}: started first, it decides")
                    decides(winner, f"{winner} started first")
                    continue
                refused = "mac" in runs and states["mac"].completed
                if refused:
                    log("mac: refused the job before it ran (runner hook or "
                        "guard); not using the Mac")
                    del runs["mac"], states["mac"]
                # GitHub ends a job no hosted Mac takes well before the
                # waiter's limit: ask the Mac now, if allowed, and hosted again.
                if "hosted" in runs and states["hosted"].completed:
                    del runs["hosted"], states["hosted"]
                    gave_up = record["hosted_tries"]
                    log(f"hosted: ended without running ({gave_up} of {tries})")
                    # A running Mac copy was made the winner above; one still
                    # waiting may be on an offline Mac, so it is cancelled.
                    if gave_up >= tries:
                        return fail("the hosted copy ended without running, "
                                    f"{gave_up} times")
                    if not mac_tried and mac_allowed:
                        add_mac("hosted gave up")
                    dispatch("hosted")
                if not runs:
                    return fail("the Mac refused and there is no hosted copy")
                if not mac_tried and mac_allowed and clock() - start >= wait_s:
                    add_mac("hosted has not started after "
                            f"{wait_s // 60} minutes")
                if ("mac" in runs and not noticed
                        and clock() - mac_at >= MAC_NOTICE_S):
                    noticed = True
                    log("The Mac has not picked its copy up (offline or busy); "
                        "the hosted copy is still queued")
            else:
                s = states[winner]
                if (s.completed and s.runner_hung and s.conclusion == "failure"
                        and winner == "mac" and first != "mac"):
                    log("mac: the test runner hung before any test started; "
                        "not using the Mac, waiting for a hosted one")
                    record["mac_hung"] = True
                    record.pop("why", None)
                    del runs["mac"], states["mac"]
                    winner = None
                    # The Mac is out, so hosted gets as many tries as a group
                    # that never had it.
                    tries = record["hosted_tries"] + HOSTED_ONLY_TRIES
                    if "hosted" not in runs:
                        dispatch("hosted")
                    continue
                if s.completed:
                    ok = s.conclusion == "success" and not s.failed_step
                    ran = " with a failed step" if s.failed_step else ""
                    return Result(ok, winner,
                                  f"{winner} concluded {s.conclusion}{ran}",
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
        live = {run_id: r for r, run_id in runs.items()
                if not states.get(r, State()).completed}
        for run_id, runner in {**uncancelled, **live}.items():
            try:
                api.cancel(run_id)
                log(f"{runner}: cancelled run {run_id}")
            except OSError as e:
                log(f"::error::{runner}: could not cancel run {run_id}: {e}")


class Api:
    """The child runs of one Apple job, through `gh api`. [gh] takes the
    arguments and returns stdout, raising OSError when the call fails."""

    def __init__(self, gh, repo, workflow, ref, job_name, inputs, *, sha,
                 sleep=time.sleep):
        self.gh, self.repo, self.workflow = gh, repo, workflow
        self.ref, self.job_name, self.inputs = ref, job_name, inputs
        self.sha, self.sleep = sha, sleep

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

    def call(self, args):
        """gh, trying a few times; only for calls that are safe to repeat."""
        for attempt in range(1, 6):
            try:
                return self.gh(args)
            except OSError as e:
                if attempt == 5:
                    raise
                self.sleep(getattr(e, "wait", None) or 5 * attempt)

    def read(self, path):
        try:
            return json.loads(self.call([path]))
        except (OSError, ValueError) as e:
            raise OSError(f"reading {path}: {e}") from e

    def state(self, run_id):
        """One request a poll: the run is read only while it lists no such job."""
        url = f"repos/{self.repo}/actions/runs/{run_id}"
        jobs = self.read(f"{url}/jobs?per_page=100")["jobs"]
        commits = {job.get("head_sha") for job in jobs}
        run = {}
        if not any(job["name"].startswith(self.job_name) for job in jobs):
            run = self.read(url)
            commits.add(run.get("head_sha"))
        if commits != {self.sha}:
            raise OSError(f"run {run_id} is of {commits}, not this run's "
                          f"commit {self.sha}")
        return state_of(run, jobs, self.job_name)

    def cancel(self, run_id):
        url = f"repos/{self.repo}/actions/runs/{run_id}"
        for attempt in range(1, 6):
            try:
                self.gh(["-X", "POST", f"{url}/cancel"])
                return
            except OSError as e:
                wait = getattr(e, "wait", None)
                if not wait:
                    # A finished run refuses the cancel.
                    if self.read(url).get("status") == "completed":
                        return
                if attempt == 5:
                    if wait and self.read(url).get("status") == "completed":
                        return
                    raise
                self.sleep(wait or 5 * attempt)


def backoff(headers, message):
    """Seconds a rate limit asks for, or None when the failure is not one."""
    status = headers.split(None, 2)[1:2]
    if status not in (["403"], ["429"]):
        return None
    fields = dict(re.findall(r"(?m)^([\w-]+):[ \t]*(\S+)", headers.lower()))
    if fields.get("retry-after", "").isdigit():
        wait = int(fields["retry-after"])
    elif fields.get("x-ratelimit-remaining") == "0":
        wait = int(fields.get("x-ratelimit-reset", "0")) - int(time.time())
    elif status == ["429"] or "rate limit" in message.lower():
        wait = 60
    else:
        return None
    return min(max(wait, 1), MAX_BACKOFF_S)


def gh(args):
    try:
        r = subprocess.run(["gh", "api", "--include", *args],
                           capture_output=True, encoding="utf-8", timeout=60)
    except subprocess.TimeoutExpired as e:
        # A hung call is a failed call, so the retries apply to it.
        raise GhError(f"gh api gave no answer in {e.timeout} s") from e
    headers, *body = re.split(r"\r?\n\r?\n", r.stdout, maxsplit=1)
    if r.returncode:
        raise GhError(r.stderr.strip(), backoff(headers, r.stderr))
    return "".join(body)


def main():
    env = os.environ
    # A cancelled job gets SIGINT then SIGTERM; both must reach the cleanup.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    api = Api(gh, env["REPO"], env["WORKFLOW"],
              env["REF"].removeprefix("refs/heads/"), env["JOB_NAME"],
              json.loads(env.get("INPUTS") or "{}"), sha=env["GITHUB_SHA"])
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
