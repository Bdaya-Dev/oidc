"""Tests the merge queue's race between a hosted Mac and the self-hosted one.

Run: python3 -m unittest tool/ci/test_apple_queue.py
"""

import json
import os
import signal
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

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
# GitHub's answer for a job no hosted Mac ever took: over, nothing ran.
GAVE_UP = State(completed=True, conclusion="cancelled")


def at(minute, state):
    return (minute * 60, state)


class Fake:
    """Each copy follows a timeline of (seconds after its dispatch, State)."""

    def __init__(self, hosted, mac=(), again=None):
        """[again] is each later hosted run's timeline, by default the first's;
        set lines["hosted3"] and so on to differ."""
        self.lines = {"hosted": [at(0, QUEUED), *hosted],
                      "hosted2": [at(0, QUEUED),
                                  *(hosted if again is None else again)],
                      "mac": [at(0, QUEUED), *mac]}
        self.now = 0
        self.dispatched, self.cancelled, self.log_lines = {}, [], []

    def dispatch(self, runner):
        n = sum(run.startswith(runner) for run in self.dispatched) + 1
        run = f"{runner}{n}" if n > 1 else runner
        self.dispatched[run] = self.now
        return run

    def state(self, run):
        if run in self.cancelled:
            last = self.states[run]
            return State(started=last.started, completed=True,
                         conclusion="cancelled", failed_step=last.failed_step)
        age = self.now - self.dispatched[run]
        line = self.lines.get(run) or self.lines["hosted2"]
        current = [s for t, s in line if t <= age][-1]
        self.states[run] = current
        return current

    states = {}

    def cancel(self, run):
        self.cancelled.append(run)

    def sleep(self, seconds):
        self.now += seconds

    def race(self, mac_allowed=True, mac_only=False, wait_min=20):
        self.states = {}
        return apple_queue.race(
            self, clock=lambda: self.now, sleep=self.sleep,
            log=self.log_lines.append, wait_s=wait_min * 60, timeout_s=350 * 60,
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


# The Mac's runner hung before any test, which the job says in its own step.
HUNG = FAILED._replace(runner_hung=True)


class HungRunnerTest(unittest.TestCase):
    def test_a_hung_mac_copy_waits_for_a_hosted_one(self):
        fake = Fake(hosted=[], again=[at(30, RUNNING), at(60, PASSED)],
                    mac=[at(1, RUNNING), at(8, HUNG)])
        result = fake.race()
        self.assertEqual((result.ok, result.run_id), (True, "hosted2"))
        self.assertEqual(list(fake.dispatched), ["hosted", "mac", "hosted2"])
        self.assertEqual(fake.cancelled, ["hosted"])

    def test_the_mac_is_not_asked_again_and_hosted_gets_five_tries(self):
        fake = Fake(hosted=[], again=[at(15, GAVE_UP)],
                    mac=[at(1, RUNNING), at(8, HUNG)])
        result = fake.race()
        self.assertFalse(result.ok)
        self.assertIn("ended without running", result.reason)
        self.assertEqual(
            list(fake.dispatched),
            ["hosted", "mac", "hosted2", "hosted3", "hosted4", "hosted5",
             "hosted6"])

    def test_a_hang_after_the_switch_to_the_mac_fails(self):
        fake = Fake(hosted=[], mac=[at(1, RUNNING), at(8, HUNG)])
        result = fake.race(mac_only=True)
        self.assertEqual((result.ok, result.winner), (False, "mac"))
        self.assertEqual(list(fake.dispatched), ["mac"])

    def test_a_hosted_copy_that_hung_fails(self):
        fake = Fake(hosted=[at(1, RUNNING), at(8, HUNG)])
        result = fake.race()
        self.assertEqual((result.ok, result.winner), (False, "hosted"))
        self.assertEqual(list(fake.dispatched), ["hosted"])

    def test_a_mac_copy_that_failed_otherwise_still_fails(self):
        fake = Fake(hosted=[], mac=[at(1, RUNNING), at(8, FAILED)])
        result = fake.race()
        self.assertEqual((result.ok, result.winner), (False, "mac"))
        self.assertEqual(list(fake.dispatched), ["hosted", "mac"])

    def test_cleanup_keeps_both_hosted_runs_apart(self):
        class Flaky(Fake):
            def cancel(self, run):
                if run == "hosted" and not self.failed:
                    self.failed = True
                    raise OSError("cancel failed")
                self.cancelled.append(run)

            def state(self, run):
                if run == "hosted2" and self.now > self.dispatched[run]:
                    raise OSError("API down")
                return super().state(run)

        fake = Flaky(hosted=[], mac=[at(1, RUNNING), at(8, HUNG)])
        fake.failed = False
        self.assertFalse(fake.race().ok)
        self.assertEqual(sorted(fake.cancelled), ["hosted", "hosted2"])

    def test_a_cancelled_mac_copy_with_the_hang_fails(self):
        fake = Fake(hosted=[], mac=[
            at(1, RUNNING), at(8, HUNG._replace(conclusion="cancelled"))])
        result = fake.race()
        self.assertEqual((result.ok, result.winner), (False, "mac"))
        self.assertEqual(list(fake.dispatched), ["hosted", "mac"])

    def test_the_hang_is_read_from_the_step_that_ran(self):
        def job(conclusion):
            return {"name": "ios", "status": "completed",
                    "conclusion": "failure", "steps": [
                        {"name": "Checkout Code", "status": "completed",
                         "conclusion": "success"},
                        {"name": "Test runner hung before any test",
                         "status": "completed", "conclusion": conclusion}]}
        for conclusion, hung in (("success", True), ("skipped", False)):
            state = apple_queue.state_of(
                {"status": "completed"}, [job(conclusion)], "ios")
            self.assertEqual(state.runner_hung, hung)


class GiveUpTest(unittest.TestCase):
    """GitHub ends a hosted job that no Mac took, long before the waiter's limit."""

    def test_before_the_mac_was_asked_asks_it_and_repeats_hosted(self):
        fake = Fake(hosted=[at(10, GAVE_UP)], again=[],
                    mac=[at(15, RUNNING), at(30, PASSED)])
        result = fake.race()
        self.assertEqual((result.ok, result.winner), (True, "mac"))
        self.assertEqual(fake.dispatched,
                         {"hosted": 0, "mac": 10 * 60, "hosted2": 10 * 60})
        self.assertEqual(fake.cancelled, ["hosted2"])

    def test_after_the_mac_was_asked_keeps_its_copy(self):
        fake = Fake(hosted=[at(27, GAVE_UP)], again=[],
                    mac=[at(20, RUNNING), at(30, PASSED)])
        result = fake.race()
        self.assertEqual((result.ok, result.winner), (True, "mac"))
        self.assertEqual(fake.dispatched,
                         {"hosted": 0, "mac": 20 * 60, "hosted2": 27 * 60})
        self.assertEqual(fake.cancelled, ["hosted2"])

    def test_the_repeated_hosted_job_can_win(self):
        fake = Fake(hosted=[at(27, GAVE_UP)],
                    again=[at(5, RUNNING), at(30, PASSED)])  # Mac offline
        result = fake.race()
        self.assertEqual((result.ok, result.run_id), (True, "hosted2"))
        self.assertEqual(fake.cancelled, ["mac"])

    def test_without_the_mac_hosted_is_tried_up_to_five_times(self):
        # A Dependabot or fork group, whatever the variable says.
        for mac_only in (False, True):
            fake = Fake(hosted=[at(15, GAVE_UP)])
            fake.lines["hosted5"] = [at(0, QUEUED), at(5, RUNNING),
                                     at(30, PASSED)]
            result = fake.race(mac_allowed=False, mac_only=mac_only)
            self.assertEqual((result.ok, result.run_id), (True, "hosted5"))
            self.assertEqual(
                list(fake.dispatched),
                ["hosted", "hosted2", "hosted3", "hosted4", "hosted5"])

    def test_the_fifth_give_up_fails_when_the_mac_is_not_allowed(self):
        fake = Fake(hosted=[at(15, GAVE_UP)])
        result = fake.race(mac_allowed=False)
        self.assertFalse(result.ok)
        self.assertIn("5 times", result.reason)
        self.assertEqual(len(fake.dispatched), 5)
        self.assertEqual(fake.now, 75 * 60)
        self.assertEqual(fake.cancelled, [])

    def test_the_waiters_limit_ends_the_tries(self):
        fake = Fake(hosted=[at(100, GAVE_UP)])
        result = fake.race(mac_allowed=False)
        self.assertEqual((result.ok, result.reason), (False, "timed out"))
        self.assertEqual(len(fake.dispatched), 4)
        self.assertEqual(fake.cancelled, ["hosted4"])

    def test_a_later_try_that_ran_and_failed_fails_at_once(self):
        fake = Fake(hosted=[at(15, GAVE_UP)],
                    again=[at(5, RUNNING), at(9, FAILED)])
        self.assertFalse(fake.race(mac_allowed=False).ok)
        self.assertEqual(list(fake.dispatched), ["hosted", "hosted2"])
        self.assertEqual(fake.now, 24 * 60)

    def test_the_second_cancels_a_mac_copy_still_waiting(self):
        # An offline Mac must not hold the queue.
        fake = Fake(hosted=[at(27, GAVE_UP)])
        self.assertFalse(fake.race().ok)
        self.assertEqual(list(fake.dispatched), ["hosted", "mac", "hosted2"])
        self.assertEqual(fake.now, 54 * 60)
        self.assertEqual(fake.cancelled, ["mac"])

    def test_the_second_keeps_a_mac_copy_that_is_running(self):
        # It starts in the same minute as the second give-up.
        fake = Fake(hosted=[at(27, GAVE_UP)],
                    mac=[at(34, RUNNING), at(60, PASSED)])
        result = fake.race()
        self.assertEqual((result.ok, result.winner), (True, "mac"))
        # The hosted run was already over, so nothing is left to cancel.
        self.assertEqual(fake.cancelled, [])

    def test_the_mac_refusing_as_hosted_gives_up_still_repeats_hosted(self):
        fake = Fake(hosted=[at(27, GAVE_UP)], mac=[at(7, REFUSED)],
                    again=[at(5, RUNNING), at(30, PASSED)])
        self.assertTrue(fake.race().ok)

    def test_a_wait_longer_than_githubs_asks_the_mac_at_the_give_up(self):
        fake = Fake(hosted=[at(27, GAVE_UP)], again=[],
                    mac=[at(1, RUNNING), at(9, PASSED)])
        self.assertTrue(fake.race(wait_min=45).ok)
        self.assertEqual(fake.dispatched["mac"], 27 * 60)

    def test_a_failed_repeat_fails_and_cancels_a_waiting_mac_copy(self):
        fake = Fake(hosted=[at(27, GAVE_UP)])
        dispatch = fake.dispatch

        def flaky(runner):
            if runner == "hosted" and fake.dispatched:
                raise OSError("api down")
            return dispatch(runner)

        fake.dispatch = flaky
        self.assertFalse(fake.race().ok)
        self.assertEqual(fake.now, 27 * 60)
        self.assertEqual(fake.cancelled, ["mac"])

    def test_a_test_that_ran_and_failed_is_not_repeated(self):
        fake = Fake(hosted=[at(5, RUNNING), at(9, FAILED)])
        self.assertFalse(fake.race().ok)
        self.assertEqual(list(fake.dispatched), ["hosted"])
        self.assertEqual(fake.now, 9 * 60)


class VerdictTest(unittest.TestCase):
    def assert_fails(self, fake, **kw):
        self.assertFalse(fake.race(**kw).ok)

    def test_a_failed_winner_fails(self):
        self.assert_fails(Fake(hosted=[at(5, RUNNING), at(30, FAILED)]))
        self.assert_fails(Fake(hosted=[], mac=[at(1, RUNNING), at(9, FAILED)]))

    def test_a_failing_winner_finishes_and_only_the_loser_is_cancelled(self):
        # Its later steps report what went wrong; cancelling would skip them.
        failing = State(started=True, started_at=RUNNING.started_at,
                        failed_step=True)
        fake = Fake(hosted=[], mac=[at(1, failing), at(9, FAILED)])
        self.assertFalse(fake.race().ok)
        self.assertEqual(fake.cancelled, ["hosted"])

    def test_a_failed_step_fails_even_a_successful_conclusion(self):
        end = State(started=True, completed=True, conclusion="success",
                    failed_step=True)
        self.assert_fails(Fake(hosted=[at(5, RUNNING), at(9, end)]))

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

    def failing_cancel(self, fake, times):
        cancel, left, tried = fake.cancel, [times], []

        def flaky(run):
            tried.append(run)
            if left[0]:
                left[0] -= 1
                raise OSError("api down")
            cancel(run)

        fake.cancel = flaky
        return tried

    def test_a_loser_that_cannot_be_cancelled_leaves_the_winner_to_decide(self):
        for end, ok in [(PASSED, True), (FAILED, False)]:
            with self.subTest(ok=ok):
                fake = Fake(hosted=[], mac=[at(1, RUNNING), at(20, end)])
                tried = self.failing_cancel(fake, 1)
                result = fake.race()
                self.assertEqual((result.ok, result.winner, result.run_id),
                                 (ok, "mac", "mac"))
                # The loser again at the end; the winner never.
                self.assertEqual(tried, ["hosted", "hosted"])
                self.assertEqual(fake.cancelled, ["hosted"])

    def test_a_loser_that_never_cancels_is_reported_and_the_winner_stands(self):
        fake = Fake(hosted=[], mac=[at(1, RUNNING), at(20, PASSED)])
        tried = self.failing_cancel(fake, 2)
        self.assertTrue(fake.race().ok)
        self.assertEqual(tried, ["hosted", "hosted"])
        self.assertTrue(any(line.startswith("::error::hosted: could not cancel")
                            for line in fake.log_lines))

    def test_a_failed_mac_dispatch_stays_on_hosted(self):
        fake = Fake(hosted=[at(40, RUNNING), at(60, PASSED)])
        dispatch = fake.dispatch

        def flaky(runner):
            if runner == "mac":
                raise OSError("api down")
            return dispatch(runner)

        fake.dispatch = flaky
        self.assertTrue(fake.race().ok)


class WaitTest(unittest.TestCase):
    def test_default_and_override(self):
        self.assertEqual(apple_queue.wait_minutes("45"), 45)
        self.assertEqual(apple_queue.wait_minutes(" 30 "), 30)

    def test_empty_or_invalid_is_20(self):
        for value in [None, "", " ", "0", "-5", "2.5", "20m", "abc", "\u0662", "301",
                      "99999999999"]:
            with self.subTest(value=value):
                self.assertEqual(apple_queue.wait_minutes(value), 20)


class RecordTest(unittest.TestCase):
    def record(self, fake, **kw):
        fake.race(**kw)
        lines = [json.loads(line) for line in fake.log_lines
                 if line.startswith("{")]
        self.assertEqual(len(lines), 1)
        return lines[0]

    def test_hosted_in_time(self):
        r = self.record(Fake(hosted=[at(5, RUNNING), at(30, PASSED)]))
        self.assertEqual(
            (r["event"], r["hosted_wait_s"], r["hosted_started"],
             r["mac_dispatched"], r["winner"], r["ok"]),
            ("apple_queue", 300, True, False, "hosted", True))
        self.assertIn("started first", r["why"])

    def test_the_tries_are_recorded(self):
        for fake, kw, tries in [
            (Fake(hosted=[at(5, RUNNING), at(30, PASSED)]), {}, 1),
            (Fake(hosted=[at(15, GAVE_UP)]), {"mac_allowed": False}, 5),
            (Fake(hosted=[at(27, GAVE_UP)]), {}, 2),
            (Fake(hosted=[], mac=[at(1, RUNNING), at(9, PASSED)]),
             {"mac_only": True}, 0),
        ]:
            with self.subTest(tries=tries):
                self.assertEqual(self.record(fake, **kw)["hosted_tries"], tries)

    def test_handover(self):
        r = self.record(Fake(hosted=[], mac=[at(1, RUNNING), at(9, PASSED)]))
        self.assertEqual(
            (r["hosted_wait_s"], r["hosted_started"], r["winner"]),
            (21 * 60, False, "mac"))

    def test_a_failure_is_recorded_too(self):
        r = self.record(Fake(hosted=[at(5, RUNNING), at(30, FAILED)]))
        self.assertFalse(r["ok"])
        self.assertIn("failed", r["why"])


class ApiTest(unittest.TestCase):
    def api(self, *replies):
        self.calls, replies = [], list(replies)

        def gh(args):
            self.calls.append(args)
            reply = replies.pop(0)
            if isinstance(reply, Exception):
                raise reply
            return reply

        self.slept = []
        return apple_queue.Api(gh, "o/r", "w.yaml", "gh-readonly-queue/main/x",
                               "ios", {"shard": "light"}, sha="abc",
                               sleep=self.slept.append)

    def test_dispatch_returns_the_run_id(self):
        api = self.api('{"workflow_run_id": 7}')
        self.assertEqual(api.dispatch("mac"), 7)
        args = " ".join(self.calls[0])
        for want in ["repos/o/r/actions/workflows/w.yaml/dispatches",
                     "ref=gh-readonly-queue/main/x", "inputs[runner]=self-hosted",
                     "inputs[shard]=light", "return_run_details=true"]:
            self.assertIn(want, args)

    def test_dispatch_without_a_run_id(self):
        for reply in ["", "{}", "not json"]:
            with self.subTest(reply=reply):
                self.assertIsNone(self.api(reply).dispatch("hosted"))

    def test_a_dispatch_is_never_retried(self):
        with self.assertRaises(OSError):
            self.api(OSError("502")).dispatch("hosted")
        self.assertEqual(len(self.calls), 1)

    def jobs(self, name="ios", sha="abc", status="queued"):
        return json.dumps({"jobs": [{"name": name, "status": status,
                                     "head_sha": sha, "steps": []}]})

    def test_a_poll_is_one_request(self):
        self.assertFalse(self.api(self.jobs()).state(7).completed)
        self.assertEqual(len(self.calls), 1)
        self.assertIn("/runs/7/jobs", self.calls[0][0])

    def test_the_run_is_read_only_while_the_job_is_missing(self):
        run = '{"status": "completed", "head_sha": "abc"}'
        state = self.api(self.jobs("guard"), run).state(7)
        self.assertEqual((state.completed, state.conclusion),
                         (True, "missing"))

    def test_a_run_of_another_commit_is_refused(self):
        # A ref that moved, or the wrong ref: its green says nothing here.
        for replies in ([self.jobs(sha="def")],
                        [self.jobs("guard", sha="def"),
                         '{"status": "queued", "head_sha": "def"}'],
                        ['{"jobs": []}', '{"status": "queued"}']):
            with self.subTest(replies=replies):
                with self.assertRaises(OSError):
                    self.api(*replies).state(7)

    def test_reads_are_retried_then_fail(self):
        self.api(OSError("502"), self.jobs()).state(7)
        with self.assertRaises(OSError):
            self.api(*[OSError("502")] * 5).state(7)

    def test_a_rate_limit_is_waited_out(self):
        limited = apple_queue.GhError("rate limit", wait=900)
        self.api(limited, self.jobs()).state(7)
        self.assertEqual(self.slept, [900])
        self.api(limited, "").cancel(7)
        self.assertEqual(self.slept, [900])
        self.assertEqual(len(self.calls), 2)

    def test_the_poll_stays_inside_the_token_limit(self):
        # 1,000 requests an hour for the repository; three waiters with two
        # children each must leave most of it for everything else.
        self.assertLessEqual(3 * 2 * 3600 / apple_queue.POLL_S, 400)

    def test_cancelling_a_finished_run_is_not_an_error(self):
        self.api(OSError("409"), '{"status": "completed"}').cancel(7)

    def test_a_cancel_that_leaves_the_run_going_is_reported(self):
        api = self.api(*[OSError("500"), '{"status": "queued"}'] * 5)
        with self.assertRaises(OSError):
            api.cancel(7)
        self.assertEqual(len(self.calls), 10)

    def test_a_failed_cancel_is_tried_again(self):
        self.api(OSError("502"), '{"status": "queued"}', "").cancel(7)
        self.assertEqual(self.slept, [5])
        self.assertIn("/runs/7/cancel", self.calls[-1][-1])

    def test_a_hanging_call_and_a_5xx_are_retried(self):
        def done(status, body, code):
            return subprocess.CompletedProcess(
                [], code, f"HTTP/2.0 {status}\r\n\r\n{body}", "gh: no")

        replies = [subprocess.TimeoutExpired("gh", 60), done("502 x", "", 1),
                   done("503 x", "", 1), done("200 OK", self.jobs(), 0)]
        api = apple_queue.Api(apple_queue.gh, "o/r", "w.yaml", "x", "ios", {},
                              sha="abc", sleep=lambda seconds: None)
        with mock.patch.object(apple_queue.subprocess, "run",
                               side_effect=replies) as run:
            self.assertFalse(api.state(7).completed)
        self.assertEqual(run.call_count, 4)

    def test_a_hanging_dispatch_fails_like_any_other_and_is_not_retried(self):
        api = apple_queue.Api(apple_queue.gh, "o/r", "w.yaml", "x", "ios", {},
                              sha="abc")
        with mock.patch.object(
                apple_queue.subprocess, "run",
                side_effect=subprocess.TimeoutExpired("gh", 60)) as run:
            with self.assertRaises(OSError):
                api.dispatch("hosted")
        self.assertEqual(run.call_count, 1)


class GhTest(unittest.TestCase):
    def gh(self, stdout, code=0, stderr=""):
        done = subprocess.CompletedProcess([], code, stdout, stderr)
        with mock.patch.object(apple_queue.subprocess, "run",
                               return_value=done) as run, \
                mock.patch.object(apple_queue.time, "time", return_value=1000):
            try:
                return apple_queue.gh(["x"])
            finally:
                self.args = run.call_args.args[0]

    def wait(self, status, headers="", stderr="gh: no"):
        with self.assertRaises(apple_queue.GhError) as raised:
            self.gh(f"HTTP/2.0 {status}\r\n{headers}\r\n{{}}", 1, stderr)
        return raised.exception.wait

    def test_returns_the_body_without_the_headers(self):
        out = self.gh('HTTP/2.0 200 OK\r\nA: b\r\n\r\n{"a": 1}')
        self.assertEqual(json.loads(out), {"a": 1})
        self.assertIn("--include", self.args)

    def test_rate_limits_say_how_long_to_wait(self):
        self.assertEqual(self.wait("429 x", "Retry-After: 30\r\n"), 30)
        self.assertEqual(self.wait(
            "403 x", "X-Ratelimit-Remaining: 0\r\nX-Ratelimit-Reset: 1600\r\n"),
            600)
        self.assertEqual(self.wait(
            "403 x", stderr="gh: You have exceeded a secondary rate limit"), 60)
        self.assertEqual(self.wait("429 x", "Retry-After: 99999\r\n"), 3600)

    def test_other_failures_do_not(self):
        self.assertIsNone(self.wait(
            "403 x", "X-Ratelimit-Remaining: 900\r\nX-Ratelimit-Reset: 1600\r\n"))
        self.assertIsNone(self.wait("502 x"))


class MainTest(unittest.TestCase):
    def main(self, result, **over):
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "out")
            env = {"REPO": "o/r", "WORKFLOW": "w.yaml", "JOB_NAME": "ios",
                   "REF": "refs/heads/gh-readonly-queue/main/x",
                   "GITHUB_SHA": "abc", "GITHUB_OUTPUT": out,
                   "GITHUB_STEP_SUMMARY": os.path.join(d, "summary"),
                   "WAIT_MINUTES": "45", "MAC_ALLOWED": "true",
                   "QUEUE_RUNNER": "", **over}
            before = signal.getsignal(signal.SIGTERM)
            try:
                with mock.patch.dict(os.environ, env), mock.patch.object(
                        apple_queue, "race", return_value=result) as race:
                    apple_queue.main()
            finally:
                self.handler = signal.getsignal(signal.SIGTERM)
                signal.signal(signal.SIGTERM, before)
                self.call = race.call_args
                self.out = open(out).read() if os.path.exists(out) else ""

    def test_passes_the_switches_and_the_commit_on(self):
        self.main(apple_queue.Result(True, "hosted", "ok", 7))
        kwargs, api = self.call.kwargs, self.call.args[0]
        self.assertEqual((kwargs["wait_s"], kwargs["mac_allowed"],
                          kwargs["mac_only"]), (45 * 60, True, False))
        self.assertEqual((api.sha, api.ref), ("abc", "gh-readonly-queue/main/x"))
        self.assertEqual(self.out, "run_id=7\n")

    def test_a_cancelled_job_reaches_the_cleanup(self):
        self.main(apple_queue.Result(True, "hosted", "ok", 7))
        with self.assertRaises(SystemExit):
            self.handler(signal.SIGTERM, None)

    def test_a_failed_race_fails_the_step(self):
        with self.assertRaises(SystemExit) as stopped:
            self.main(apple_queue.Result(False, None, "no"))
        self.assertNotIn(stopped.exception.code, (0, None))
        self.assertEqual(self.out, "")


class EntryPointTest(unittest.TestCase):
    """main() with nothing of this module replaced but GitHub and the clock."""

    def mac_dispatched_after(self, variable):
        now, sent = [0], {}

        def gh(args):
            path = next(a for a in args if a.startswith("repos/"))
            if path.endswith("/dispatches"):
                runner = "mac" if "inputs[runner]=self-hosted" in args else "hosted"
                sent[runner] = now[0]
                return json.dumps({"workflow_run_id": 1 if runner == "hosted" else 2})
            if path.endswith("/cancel"):
                return ""
            # The hosted copy never starts; the Mac's passes at once.
            mac = "/runs/2/" in path
            step = [{"name": "Checkout Code", "status": "completed",
                     "conclusion": "success"}] if mac else []
            return json.dumps({"jobs": [{
                "name": "ios", "head_sha": "abc", "steps": step,
                "status": "completed" if mac else "queued",
                "conclusion": "success" if mac else None}]})

        with tempfile.TemporaryDirectory() as d:
            env = {"REPO": "o/r", "WORKFLOW": "w.yaml", "JOB_NAME": "ios",
                   "REF": "refs/heads/gh-readonly-queue/main/x",
                   "GITHUB_SHA": "abc", "MAC_ALLOWED": "true",
                   "QUEUE_RUNNER": "", "WAIT_MINUTES": variable,
                   "GITHUB_OUTPUT": os.path.join(d, "out"),
                   "GITHUB_STEP_SUMMARY": os.path.join(d, "summary")}

            def sleep(seconds):
                now[0] += seconds

            before = signal.getsignal(signal.SIGTERM)
            try:
                with mock.patch.dict(os.environ, env), \
                        mock.patch.object(apple_queue, "gh", gh), \
                        mock.patch.object(apple_queue.time, "monotonic",
                                          lambda: now[0]), \
                        mock.patch.object(apple_queue.time, "sleep", sleep), \
                        mock.patch("builtins.print"):
                    apple_queue.main()
            finally:
                signal.signal(signal.SIGTERM, before)
        return sent["mac"] - sent["hosted"]

    def test_the_mac_is_asked_after_20_minutes_unless_the_variable_says(self):
        self.assertEqual(self.mac_dispatched_after(""), 20 * 60)
        self.assertEqual(self.mac_dispatched_after("45"), 45 * 60)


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
