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
        env = dict(os.environ, GH_TOKEN="t", GITHUB_REPOSITORY="o/r", CONCLUSION="failure",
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
            for key in ["GH_TOKEN", "GITHUB_REPOSITORY", "CONCLUSION"]:
                os.environ.pop(key, None)
            sys.stdout, real = io.StringIO(), sys.stdout
            try:
                self.assertEqual(nightly_issue.main(), 1)
            finally:
                sys.stdout = real
        finally:
            os.environ.clear()
            os.environ.update(saved)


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
        self.assertEqual(job["permissions"], {"contents": "read", "issues": "write"})
        self.assertIn("github.event.workflow_run.event == 'schedule'", job["if"])
        self.assertIn("github.event.workflow_run.head_branch == 'main'", job["if"])
        # Two reports at once could each open the issue. The running one is
        # never cancelled half-way.
        self.assertEqual(job.get("concurrency"), {"group": "nightly-report", "cancel-in-progress": False})
        with open(os.path.join(ROOT, ".github", "workflows", "tests.yaml"), encoding="utf-8") as f:
            self.assertEqual(yaml.safe_load(f)["name"], "Test and Code Coverage")


if __name__ == "__main__":
    unittest.main()
