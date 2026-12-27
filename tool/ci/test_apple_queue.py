"""Tests the merge queue's race between a hosted Mac and the self-hosted one.

Run: python3 -m unittest tool/ci/test_apple_queue.py
"""

import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import apple_queue  # noqa: E402
from apple_queue import State  # noqa: E402

QUEUED = State()
RUNNING = State(started=True, started_at="2026-01-01T00:00:00Z")
PASSED = State(started=True, completed=True, conclusion="success")
FAILED = State(started=True, completed=True, conclusion="failure",
               failed_step=True)
# Refused by the job-started hook (or the workflow's guard): over, nothing ran.
REFUSED = State(completed=True, conclusion="failure")


def at(minute, state):
    return (minute * 60, state)


class Fake:
    """Each copy follows a timeline of (seconds after its dispatch, State)."""

    def __init__(self, hosted, mac=()):
        self.lines = {"hosted": [at(0, QUEUED), *hosted],
                      "mac": [at(0, QUEUED), *mac]}
        self.now = 0
        self.dispatched, self.cancelled, self.log_lines = {}, [], []

    def dispatch(self, runner):
        self.dispatched[runner] = self.now
        return runner

    def state(self, run):
        if run in self.cancelled:
            last = self.states[run]
            return State(started=last.started, completed=True,
                         conclusion="cancelled", failed_step=last.failed_step)
        age = self.now - self.dispatched[run]
        current = [s for t, s in self.lines[run] if t <= age][-1]
        self.states[run] = current
        return current

    states = {}

    def cancel(self, run):
        self.cancelled.append(run)

    def sleep(self, seconds):
        self.now += seconds

    def race(self, mac_allowed=True, mac_only=False):
        self.states = {}
        return apple_queue.race(
            self, clock=lambda: self.now, sleep=self.sleep,
            log=self.log_lines.append, wait_s=20 * 60, timeout_s=350 * 60,
            mac_allowed=mac_allowed, mac_only=mac_only)


class RaceTest(unittest.TestCase):
    def test_hosted_in_time_never_touches_the_mac(self):
        fake = Fake(hosted=[at(5, RUNNING), at(30, PASSED)])
        self.assertTrue(fake.race().ok)
        self.assertEqual(list(fake.dispatched), ["hosted"])
        self.assertEqual(fake.cancelled, [])

    def test_slow_hosted_hands_over_after_the_wait(self):
        fake = Fake(hosted=[], mac=[at(1, RUNNING), at(20, PASSED)])
        result = fake.race()
        self.assertTrue(result.ok)
        self.assertEqual(result.winner, "mac")
        self.assertEqual(fake.dispatched["mac"], 20 * 60)
        self.assertEqual(fake.cancelled, ["hosted"])

    def test_hosted_can_still_win_after_the_handover(self):
        fake = Fake(hosted=[at(25, RUNNING), at(40, PASSED)])  # Mac offline
        result = fake.race()
        self.assertTrue(result.ok)
        self.assertEqual(result.winner, "hosted")
        self.assertEqual(fake.cancelled, ["mac"])
        self.assertTrue(any("Mac" in line for line in fake.log_lines))

    def test_mac_that_refuses_is_dropped_and_hosted_awaited(self):
        fake = Fake(hosted=[at(40, RUNNING), at(60, PASSED)],
                    mac=[at(1, REFUSED)])
        result = fake.race()
        self.assertTrue(result.ok)
        self.assertEqual(result.winner, "hosted")
        self.assertEqual(list(fake.dispatched), ["hosted", "mac"])

    def test_ineligible_group_never_gets_a_mac_copy(self):
        for mac_only in (False, True):
            fake = Fake(hosted=[at(90, RUNNING), at(120, PASSED)])
            self.assertTrue(fake.race(mac_allowed=False, mac_only=mac_only).ok)
            self.assertEqual(list(fake.dispatched), ["hosted"])

    def test_override_goes_straight_to_the_mac(self):
        fake = Fake(hosted=[], mac=[at(1, RUNNING), at(20, PASSED)])
        self.assertTrue(fake.race(mac_only=True).ok)
        self.assertEqual(list(fake.dispatched), ["mac"])


class VerdictTest(unittest.TestCase):
    def assert_fails(self, fake, **kw):
        self.assertFalse(fake.race(**kw).ok)

    def test_a_failed_winner_fails(self):
        self.assert_fails(Fake(hosted=[at(5, RUNNING), at(30, FAILED)]))
        self.assert_fails(Fake(hosted=[], mac=[at(1, RUNNING), at(9, FAILED)]))

    def test_cancelled_or_skipped_winner_fails(self):
        for conclusion in ("cancelled", "timed_out", "skipped", "neutral", None):
            with self.subTest(conclusion=conclusion):
                end = State(started=True, completed=True, conclusion=conclusion)
                self.assert_fails(Fake(hosted=[at(5, RUNNING), at(9, end)]))

    def test_hosted_ending_without_running_fails(self):
        for conclusion in ("success", "skipped", "failure", "cancelled"):
            with self.subTest(conclusion=conclusion):
                self.assert_fails(Fake(hosted=[at(3, State(
                    completed=True, conclusion=conclusion))]))

    def test_both_started_and_one_failed_fails(self):
        # Both pick up between two polls; the earlier one passes.
        early = State(started=True, started_at="2026-01-01T00:00:00Z")
        failing = State(started=True, started_at="2026-01-01T00:00:05Z",
                        failed_step=True)
        fake = Fake(hosted=[at(21, early), at(40, PASSED)],
                    mac=[at(1, failing)])
        self.assert_fails(fake)

    def test_the_cancelled_copys_cleanup_cannot_fail_the_verdict(self):
        # A cancelled job still runs its always() steps, which may fail.
        fake = Fake(hosted=[], mac=[at(1, RUNNING), at(20, PASSED)])
        state = fake.state

        def cleanup_fails(run):
            if run in fake.cancelled:
                return State(started=True, completed=True,
                             conclusion="cancelled", failed_step=True)
            return state(run)

        def both_started(run):
            if run == "hosted" and fake.now >= 21 * 60:
                return cleanup_fails(run) if run in fake.cancelled else State(
                    started=True, started_at="2026-01-01T00:00:09Z")
            return cleanup_fails(run)

        fake.state = both_started
        self.assertTrue(fake.race().ok)

    def test_override_and_the_mac_refuses_fails(self):
        self.assert_fails(Fake(hosted=[], mac=[at(1, REFUSED)]), mac_only=True)

    def test_nothing_ever_starts_fails_and_cancels_both(self):
        fake = Fake(hosted=[])
        self.assert_fails(fake)
        self.assertEqual(sorted(fake.cancelled), ["hosted", "mac"])

    def test_missing_run_id_fails(self):
        fake = Fake(hosted=[])
        fake.dispatch = lambda runner: None
        self.assert_fails(fake)

    def test_children_are_cancelled_when_the_waiter_dies(self):
        fake = Fake(hosted=[])

        def die(seconds):
            raise KeyboardInterrupt

        fake.sleep = die
        with self.assertRaises(KeyboardInterrupt):
            fake.race()
        self.assertEqual(fake.cancelled, ["hosted"])

    def test_a_failed_mac_dispatch_stays_on_hosted(self):
        fake = Fake(hosted=[at(40, RUNNING), at(60, PASSED)])
        dispatch = fake.dispatch

        def flaky(runner):
            if runner == "mac":
                raise OSError("api down")
            return dispatch(runner)

        fake.dispatch = flaky
        self.assertTrue(fake.race().ok)


class StateTest(unittest.TestCase):
    def job(self, **over):
        return {"name": "ios (light) / ios", "status": "in_progress",
                "conclusion": None, "started_at": "2026-01-01T00:00:00Z",
                "steps": [], **over}

    def step(self, name, status="completed", conclusion="success"):
        return {"name": name, "status": status, "conclusion": conclusion}

    def state(self, jobs, run_status="in_progress", run_conclusion=None):
        return apple_queue.state_of(
            {"status": run_status, "conclusion": run_conclusion}, jobs, "ios")

    def test_started_means_the_checkout_step_began(self):
        hook = [self.step("Set up job"), self.step("Set up runner")]
        self.assertFalse(self.state([self.job(steps=hook)]).started)
        began = [*hook, self.step("Checkout Code", "in_progress", None)]
        self.assertTrue(self.state([self.job(steps=began)]).started)
        skipped = [*hook, self.step("Checkout Code", "completed", "skipped")]
        self.assertFalse(self.state([self.job(steps=skipped)]).started)

    def test_the_guard_job_is_not_the_apple_job(self):
        guard = self.job(name="guard", status="completed", conclusion="success",
                         steps=[self.step("Checkout Code")])
        self.assertFalse(self.state([guard]).completed)

    def test_a_finished_run_without_the_job_is_over_and_not_success(self):
        state = self.state([], "completed", "success")
        self.assertTrue(state.completed)
        self.assertNotEqual(state.conclusion, "success")

    def test_failed_step_is_reported(self):
        steps = [self.step("Checkout Code"),
                 self.step("Tests", conclusion="failure")]
        self.assertTrue(self.state([self.job(steps=steps)]).failed_step)


if __name__ == "__main__":
    unittest.main()
