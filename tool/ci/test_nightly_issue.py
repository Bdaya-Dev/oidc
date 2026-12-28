"""Tests for tool/ci/nightly_issue.py and the workflow that runs it.

Run: python3 -m unittest tool/ci/test_nightly_issue.py
"""

import io
import os
import sys
import unittest
import urllib.error

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
sys.path.insert(0, HERE)

import nightly_issue  # noqa: E402

BASE = "https://api.test/repos/o/r"


class FakeGitHub:
    def __init__(self, issues=(), label=True):
        self.issues = [dict(i) for i in issues]
        self.label = label
        self.calls = []

    def __call__(self, method, url, body=None):
        self.calls.append((method, url.replace(BASE, ""), body))
        path = url.replace(BASE, "")
        if method == "GET" and path.startswith("/issues?"):
            return [i for i in self.issues if i.get("state", "open") == "open"]
        if method == "GET" and path.startswith("/labels/"):
            if not self.label:
                raise urllib.error.HTTPError(url, 404, "Not Found", {}, io.BytesIO(b""))
            return {"name": nightly_issue.LABEL}
        if method == "POST" and path == "/labels":
            self.label = True
            return {"name": body["name"]}
        if method == "POST" and path == "/issues":
            issue = {"number": 100 + len(self.issues), "title": body["title"], "state": "open"}
            self.issues.append(issue)
            return issue
        if method == "POST" and path.endswith("/comments"):
            return {"id": 1}
        if method == "PATCH" and path.startswith("/issues/"):
            n = int(path.rsplit("/", 1)[1])
            for i in self.issues:
                if i["number"] == n:
                    i.update(body)
            return {"number": n}
        raise AssertionError(f"unexpected call {method} {path}")

    def writes(self):
        return [(m, p) for m, p, _ in self.calls if m != "GET"]


OPEN = {"number": 7, "title": nightly_issue.TITLE, "state": "open"}


class ReportTest(unittest.TestCase):
    def report(self, gh, conclusion):
        return nightly_issue.report(gh, BASE, conclusion, "https://run/1", "a" * 40)

    def test_a_failure_opens_one_labelled_issue(self):
        gh = FakeGitHub(label=False)
        out = self.report(gh, "failure")
        self.assertEqual(out["action"], "opened")
        self.assertEqual(gh.writes(), [("POST", "/labels"), ("POST", "/issues")])
        body = [b for m, p, b in gh.calls if p == "/issues"][0]
        self.assertEqual(body["labels"], [nightly_issue.LABEL])
        self.assertIn("https://run/1", body["body"])

    def test_a_second_failure_comments_instead_of_opening_another(self):
        gh = FakeGitHub([OPEN])
        for conclusion in ["failure", "cancelled", "timed_out"]:
            with self.subTest(conclusion=conclusion):
                out = self.report(gh, conclusion)
                self.assertEqual((out["action"], out["issue"]), ("commented", 7))
        self.assertNotIn(("POST", "/issues"), gh.writes())

    def test_a_green_nightly_closes_the_issue(self):
        gh = FakeGitHub([OPEN])
        out = self.report(gh, "success")
        self.assertEqual((out["action"], out["issue"]), ("closed", 7))
        self.assertEqual(gh.writes(), [("POST", "/issues/7/comments"), ("PATCH", "/issues/7")])
        self.assertEqual(gh.issues[0]["state"], "closed")

    def test_a_green_nightly_with_no_issue_writes_nothing(self):
        gh = FakeGitHub()
        self.assertEqual(self.report(gh, "success")["action"], "none")
        self.assertEqual(gh.writes(), [])

    def test_only_an_issue_with_the_exact_title_counts(self):
        other = {"number": 3, "title": "Something else", "state": "open"}
        pr = dict(OPEN, number=4, pull_request={})
        gh = FakeGitHub([other, pr])
        self.assertEqual(self.report(gh, "failure")["action"], "opened")

    def test_api_errors_fail_the_job(self):
        env = dict(os.environ, GH_TOKEN="t", GITHUB_REPOSITORY="o/r", CONCLUSION="success",
                   RUN_ID="9",
                   GITHUB_API_URL="http://127.0.0.1:9")
        saved = os.environ.copy()
        try:
            os.environ.clear()
            os.environ.update(env)
            out = io.StringIO()
            sys.stdout, real = out, sys.stdout
            try:
                code = nightly_issue.main()
            finally:
                sys.stdout = real
        finally:
            os.environ.clear()
            os.environ.update(saved)
        self.assertEqual(code, 1)
        self.assertIn("::error::nightly_issue:", out.getvalue())

    def test_missing_inputs_fail_the_job(self):
        saved = os.environ.copy()
        try:
            for key in ["GH_TOKEN", "GITHUB_REPOSITORY", "CONCLUSION", "RUN_ID"]:
                os.environ.pop(key, None)
            sys.stdout, real = io.StringIO(), sys.stdout
            try:
                self.assertEqual(nightly_issue.main(), 1)
            finally:
                sys.stdout = real
        finally:
            os.environ.clear()
            os.environ.update(saved)


def job(name, conclusion="success", number=1, steps=None):
    ran = conclusion != "cancelled"
    if steps is None:
        steps = [{"name": "Run", "conclusion": conclusion}] if ran else []
    return {"id": number, "name": name, "conclusion": conclusion, "started_at": "t1",
            "runner_name": "runner" if ran else "", "steps": steps}


def gate(*failed):
    steps = [{"name": s, "conclusion": "failure"} for s in failed]
    return job("ci-gate", "failure", 3, steps)


NO_MAC = job("macos / macos", "cancelled", 2)
GATE = gate(nightly_issue.VERDICT_STEP)


class FakeRun:
    """A nightly run: [attempts] lists each attempt's jobs. As on GitHub, a job
    carried into a later attempt has a new id and no annotations, and a job that
    was rerun has a new start time."""

    def __init__(self, *attempts, note=nightly_issue.NOT_ACQUIRED, refuse=False):
        self.attempts, self.note, self.refuse = [list(attempts[0])], note, refuse
        self.later = list(attempts[1:])
        self.current = 1
        self.posts = []
        self.annotated = {j["id"] for j in attempts[0]}

    def __call__(self, method, url, body=None):
        path = url.replace(BASE, "")
        if method == "POST":
            if self.refuse:
                raise OSError("403")
            self.posts.append(path)
            self.rerun(path)
            return None
        if path.startswith("/check-runs/"):
            if int(path.split("/")[2]) not in self.annotated:
                return []
            return [{"annotation_level": "failure", "message": self.note}]
        if "/attempts/" in path:
            return {"jobs": self.attempts[int(path.split("/")[5]) - 1]}
        red = any(j["conclusion"] not in ("success", "skipped") for j in self.attempts[-1])
        return {"run_attempt": self.current, "status": "completed",
                "conclusion": "failure" if red else "success"}

    def rerun(self, path):
        self.current += 1
        after = self.later.pop(0) if self.later else None
        jobs = []
        for old in self.attempts[-1]:
            new = dict(old, id=old["id"] + 100)
            asked = (path.endswith(f"/jobs/{old['id']}/rerun") or old["name"] == "ci-gate"
                     or (path.endswith("/rerun-failed-jobs") and old["conclusion"] != "success"))
            if asked:
                for given in after or ():
                    if given["name"] == old["name"]:
                        new = dict(given, id=new["id"])
                new["started_at"] = f"t{self.current}"
                self.annotated.add(new["id"])
            jobs.append(new)
        self.attempts.append(jobs)


class RetryTest(unittest.TestCase):
    def retry(self, run, clock=lambda: 0):
        return nightly_issue.retry(run, BASE, 9, sleep=lambda _: None, clock=clock)

    def outcome(self, out):
        return out["conclusion"], out["names"], out["only"]

    def test_a_job_that_never_started_is_rerun_until_it_runs(self):
        run = FakeRun([NO_MAC, GATE], [job("macos / macos"), job("ci-gate")])
        self.assertEqual(self.outcome(self.retry(run)), ("success", [], False))
        self.assertEqual(run.posts, ["/actions/runs/9/rerun-failed-jobs"])

    def test_it_stops_after_five_attempts(self):
        run = FakeRun([NO_MAC, GATE])
        self.assertEqual(self.outcome(self.retry(run)), ("failure", ["macos / macos"], True))
        self.assertEqual(run.current, nightly_issue.TRIES)
        self.assertEqual(len(run.posts), 4)

    def test_a_job_that_ran_and_failed_is_not_rerun(self):
        for name in ["macos / macos", "ios (light) / ios", "linux (rest)"]:
            with self.subTest(name=name):
                run = FakeRun([job(name, "failure"), GATE])
                self.assertEqual(self.outcome(self.retry(run)), ("failure", [], False))
                self.assertEqual(run.posts, [])

    def test_beside_a_real_failure_every_unstarted_job_is_tried_and_named(self):
        names = ["ios (heavy) / ios", "ios (light) / ios", "macos / macos"]
        failed = job("linux (rest)", "failure", 4)
        waiting = [job(n, "cancelled", 10 + i) for i, n in enumerate(names)]
        run = FakeRun([*waiting, failed, GATE])
        self.assertEqual(self.outcome(self.retry(run)), ("failure", names, False))
        # Each copy has a new id; the three are taken in turn.
        self.assertEqual(run.posts, [f"/actions/jobs/{i}/rerun" for i in (10, 111, 212, 310)])

    def test_the_unstarted_jobs_stay_known_after_one_of_them_runs(self):
        heavy = job("ios (heavy) / ios", "cancelled", 10)
        failed = job("linux (rest)", "failure", 4)
        run = FakeRun([heavy, NO_MAC, failed, GATE], [job("ios (heavy) / ios")],
                      [job("macos / macos")])
        self.assertEqual(self.outcome(self.retry(run)), ("failure", [], False))
        self.assertEqual(run.posts, ["/actions/jobs/10/rerun", "/actions/jobs/102/rerun"])

    def test_a_run_already_rerun_reads_the_earlier_annotations(self):
        run = FakeRun([NO_MAC, job("linux (rest)", "failure", 4), GATE])
        run.rerun("/actions/jobs/4/rerun")
        self.assertEqual(self.retry(run)["conclusion"], "failure")
        self.assertEqual(run.posts[0], "/actions/jobs/102/rerun")

    def test_a_cancelled_job_without_githubs_annotation_is_not_rerun(self):
        run = FakeRun([NO_MAC, GATE], note="The run was canceled by @someone.")
        self.assertEqual(self.outcome(self.retry(run)), ("failure", [], False))
        self.assertEqual(run.posts, [])

    def test_only_no_machine(self):
        for extra, only in [([GATE], True), ([job("web", "failure"), GATE], False),
                            ([gate("Test the token comparison tool",
                                   nightly_issue.VERDICT_STEP)], False),
                            ([gate("Test the gate and the change filters")], False)]:
            with self.subTest(extra=extra):
                out = self.retry(FakeRun([NO_MAC, *extra], refuse=True))
                self.assertEqual(out["only"], only)

    def test_a_refused_rerun_keeps_what_is_known(self):
        out = self.retry(FakeRun([NO_MAC, GATE], refuse=True))
        self.assertEqual(self.outcome(out), ("failure", ["macos / macos"], True))
        self.assertIn("OSError", out["error"])

    def test_an_unreadable_annotation_does_not_keep_what_has_since_run(self):
        heavy = job("ios (heavy) / ios", "cancelled", 10)
        run = FakeRun([heavy, NO_MAC, GATE],
                      [job("ios (heavy) / ios"), job("macos / macos", "failure")])

        def call(method, url, body=None):
            if run.current > 1 and "/check-runs/" in url:
                raise OSError("502")
            # The second copy started elsewhere, so it must be read again.
            got = run(method, url, body)
            if run.current > 1 and "/attempts/2/" in url:
                got = {"jobs": [dict(j, started_at="t9") for j in got["jobs"]]}
            return got

        run.later = [[job("ios (heavy) / ios"), NO_MAC]]
        out = self.retry(call)
        self.assertEqual((out["names"], out["only"]), (["macos / macos"], False))
        self.assertIn("OSError", out["error"])

    def test_a_rerun_that_takes_too_long_keeps_what_is_known(self):
        times = iter([0, nightly_issue.TIMEOUT_S])
        out = self.retry(FakeRun([NO_MAC, GATE]), clock=lambda: next(times))
        self.assertEqual(out["names"], ["macos / macos"])
        self.assertIn("TimeoutError", out["error"])


class NoMachineReportTest(unittest.TestCase):
    def report(self, gh, only):
        return nightly_issue.report(gh, BASE, "failure", "https://run/1", "a" * 40,
                                    ["macos / macos"], only)

    def test_the_open_issue_says_macos_was_not_tested(self):
        gh = FakeGitHub([OPEN])
        self.report(gh, True)
        comment = gh.calls[1][2]["body"]
        self.assertTrue(comment.startswith(nightly_issue.NO_MACHINE), comment)
        self.assertNotIn("selection rule", comment)
        self.assertEqual(gh.issues[0]["title"], nightly_issue.NO_MACHINE_TITLE)

    def test_a_real_failure_beside_it_keeps_the_failing_title(self):
        gh = FakeGitHub([dict(OPEN, title=nightly_issue.NO_MACHINE_TITLE)])
        self.report(gh, False)
        self.assertEqual(gh.issues[0]["title"], nightly_issue.TITLE)
        self.assertIn(nightly_issue.NO_MACHINE, gh.calls[1][2]["body"])

    def test_the_new_title_is_found_again_and_closed(self):
        gh = FakeGitHub(label=True)
        self.report(gh, True)
        self.assertEqual(gh.issues[0]["title"], nightly_issue.NO_MACHINE_TITLE)
        out = nightly_issue.report(gh, BASE, "success", "https://run/2", "b" * 40)
        self.assertEqual(out["action"], "closed")


class WorkflowTest(unittest.TestCase):
    def test_the_report_runs_only_for_nightlies_with_issues_write_on_that_job_only(self):
        import yaml
        with open(os.path.join(ROOT, ".github", "workflows", "nightly_report.yaml"), encoding="utf-8") as f:
            wf = yaml.safe_load(f)
        on = wf.get("on", wf.get(True))
        self.assertEqual(on["workflow_run"]["workflows"], ["Test and Code Coverage"])
        self.assertEqual(on["workflow_run"]["types"], ["completed"])
        self.assertEqual(wf["permissions"], {})
        (job,) = wf["jobs"].values()
        self.assertEqual(job["permissions"], {"actions": "write", "checks": "read",
                                              "contents": "read", "issues": "write"})
        self.assertIn("triggering_actor.login != 'github-actions[bot]'", job["if"])
        self.assertGreater(job["timeout-minutes"] * 60, nightly_issue.TIMEOUT_S)
        with open(os.path.join(ROOT, ".github", "workflows", "tests.yaml"), encoding="utf-8") as f:
            steps = yaml.safe_load(f)["jobs"]["ci-gate"]["steps"]
        self.assertEqual(steps[-1]["name"], nightly_issue.VERDICT_STEP)
        self.assertIn("github.event.workflow_run.event == 'schedule'", job["if"])
        self.assertIn("github.event.workflow_run.head_branch == 'main'", job["if"])
        # Two reports at once could each open the issue. The running one is
        # never cancelled half-way.
        self.assertEqual(job.get("concurrency"), {"group": "nightly-report", "cancel-in-progress": False})
        with open(os.path.join(ROOT, ".github", "workflows", "tests.yaml"), encoding="utf-8") as f:
            self.assertEqual(yaml.safe_load(f)["name"], "Test and Code Coverage")


if __name__ == "__main__":
    unittest.main()
