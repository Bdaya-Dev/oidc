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

from typing import NamedTuple

POLL_S = 20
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

    def fail(reason):
        return Result(False, None, reason)

    def dispatch(runner):
        run = api.dispatch(runner)
        if not run:
            raise OSError(f"dispatching the {runner} copy returned no run id")
        runs[runner] = run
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
                                  f"{winner} concluded {s.conclusion}")
            if clock() - start >= timeout_s:
                return fail("timed out")
            sleep(POLL_S)

    try:
        return run()
    except OSError as e:
        return fail(f"could not run the job: {e}")
    finally:
        for runner in runs:
            if not states.get(runner, State()).completed:
                cancel(runner)
