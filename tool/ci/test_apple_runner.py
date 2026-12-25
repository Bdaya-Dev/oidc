"""Tests which runner the Apple jobs get, and that the workflows use it.

Run: python3 -m unittest tool/ci/test_apple_runner.py
"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import apple_runner  # noqa: E402

WORKFLOWS = os.path.join(HERE, os.pardir, os.pardir, ".github", "workflows")
REPO = "Bdaya-Dev/oidc"
LABEL = "ci:self-hosted-mac"


def pr(**over):
    env = {"EVENT_NAME": "pull_request", "REPO": REPO, "ACTOR": "dev",
           "PR_HEAD_REPO": REPO, "PR_AUTHOR": "dev", "PR_LABELS": json.dumps([LABEL])}
    env.update(over)
    return env


def queue(**over):
    env = {"EVENT_NAME": "merge_group", "REPO": REPO, "ACTOR": "dev", "QUEUE_RUNNER": ""}
    env.update(over)
    return env


def pull(head=REPO, author="dev"):
    return {"head": {"repo": None if head is None else {"full_name": head}},
            "user": {"login": author}}


def decide(env, subjects=("fix: a (#1)",), pulls=None):
    pulls = {1: pull()} if pulls is None else pulls
    return apple_runner.decide(env, lambda: list(subjects), pulls.__getitem__)[0]


class PullRequestTest(unittest.TestCase):
    def test_labelled_same_repo_pr_is_self_hosted(self):
        self.assertTrue(decide(pr()))

    def test_unlabelled_pr_is_hosted(self):
        self.assertFalse(decide(pr(PR_LABELS="[]")))
        self.assertFalse(decide(pr(PR_LABELS=json.dumps([LABEL + "-not"]))))

    def test_fork_is_never_self_hosted(self):
        self.assertFalse(decide(pr(PR_HEAD_REPO="someone/oidc")))
        self.assertFalse(decide(pr(PR_HEAD_REPO="")))

    def test_dependabot_is_never_self_hosted(self):
        self.assertFalse(decide(pr(ACTOR="dependabot[bot]")))
        self.assertFalse(decide(pr(PR_AUTHOR="dependabot[bot]")))

    def test_queue_switch_does_not_change_pull_requests(self):
        self.assertTrue(decide(pr(QUEUE_RUNNER="hosted")))


class MergeGroupTest(unittest.TestCase):
    def test_merge_group_is_self_hosted_by_default(self):
        self.assertTrue(decide(queue()))
        self.assertTrue(decide(queue(QUEUE_RUNNER="self-hosted")))

    def test_switch_set_to_hosted(self):
        self.assertFalse(decide(queue(QUEUE_RUNNER="hosted")))

    def test_unknown_switch_value_is_hosted(self):
        self.assertFalse(decide(queue(QUEUE_RUNNER="Hosted ")))

    def test_fork_pr_anywhere_in_the_group_is_hosted(self):
        pulls = {1: pull(), 2: pull(head="someone/oidc")}
        self.assertFalse(decide(queue(), ["a (#2)", "b (#1)"], pulls))
        self.assertFalse(decide(queue(), pulls={1: pull(head=None)}))

    def test_dependabot_pr_is_hosted(self):
        self.assertFalse(decide(queue(), pulls={1: pull(author="dependabot[bot]")}))

    def test_only_the_number_github_appends_counts(self):
        pulls = {1: pull(), 2: pull(head="someone/oidc")}
        self.assertFalse(decide(queue(), ["revert (#1) (#2)"], pulls))

    def test_anything_unknown_is_hosted(self):
        self.assertFalse(decide(queue(), ["no number"]))
        self.assertFalse(decide(queue(), []))
        self.assertFalse(decide(queue(), pulls={}))  # lookup fails


class OtherEventTest(unittest.TestCase):
    def test_push_and_dispatch_are_hosted(self):
        for event in ["push", "workflow_dispatch", "pull_request_target"]:
            with self.subTest(event=event):
                self.assertFalse(decide(pr(EVENT_NAME=event)))


class MainTest(unittest.TestCase):
    def test_writes_the_output(self):
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "out")
            env = {**os.environ, **pr(), "GITHUB_OUTPUT": out}
            subprocess.run([sys.executable, os.path.join(HERE, "apple_runner.py")],
                           env=env, check=True, capture_output=True)
            with open(out) as f:
                self.assertEqual(f.read(), "self_hosted=true\n")


class WorkflowTest(unittest.TestCase):
    def jobs(self, name):
        yq = shutil.which("yq")
        if yq is None:
            self.skipTest("yq not on PATH; the ci-gate job runs this")
        r = subprocess.run([yq, "-o=json", ".jobs", os.path.join(WORKFLOWS, name)],
                           capture_output=True, check=True)
        return json.loads(r.stdout)

    def test_apple_jobs_use_the_picked_runner(self):
        jobs = self.jobs("tests.yaml")
        picked = "needs.apple-runner.outputs.self_hosted == 'true'"
        for name, runs_on, timeout in [("darwin-coordinator", "runs-on", 75),
                                       ("ios", "runs-on", 120),
                                       ("macos", "with", None)]:
            with self.subTest(job=name):
                job = jobs[name]
                self.assertIn("apple-runner", job["needs"])
                value = job[runs_on]["runs_on"] if name == "macos" else job[runs_on]
                self.assertIn(picked, value)
                self.assertNotIn("github.event", value)
                if timeout:
                    self.assertIn(f"{picked} && {timeout} ||", job["timeout-minutes"])

    def test_self_hosted_macos_job_has_room_to_wait(self):
        job = self.jobs("macos_integration.yaml")["macos"]
        self.assertIn("'self-hosted') && 120 || 60", job["timeout-minutes"])


if __name__ == "__main__":
    unittest.main()
