"""Tests how the workflows wire the merge queue's Mac race.

Run: python3 -m unittest tool/ci/test_apple_queue_workflows.py
"""

import json
import os
import shutil
import subprocess
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import apple_queue  # noqa: E402

WORKFLOWS = os.path.join(HERE, os.pardir, os.pardir, ".github", "workflows")
CALLED = {"ios": "ios_integration.yaml", "macos": "macos_integration.yaml"}
# What the called job runs on. The ios27 shard's image is fixed in the workflow:
# no input or guard answer can move it to the Mac.
PICKED = "fromJSON(inputs.runs_on || needs.guard.outputs.runs_on)"
RUNS_ON = {"ios": "${{ inputs.shard == 'ios27' && 'xcode-27' || %s }}" % PICKED,
           "macos": "${{ %s }}" % PICKED}


def load(name):
    yq = shutil.which("yq")
    if yq is None:
        raise unittest.SkipTest("yq not on PATH; the ci-gate job runs this")
    r = subprocess.run([yq, "-o=json", ".", os.path.join(WORKFLOWS, name)],
                       capture_output=True, check=True)
    return json.loads(r.stdout)


class HungRunnerStepTest(unittest.TestCase):
    def test_the_ios_job_names_the_hang_as_the_waiter_reads_it(self):
        steps = load(CALLED["ios"])["jobs"]["ios"]["steps"]
        step = next(s for s in steps if s.get("name") == apple_queue.HUNG_STEP)
        source = next(s for s in steps if s.get("id") == "integration")
        self.assertIn("run_tallied.sh xcresult", source["run"])
        self.assertIn(
            "steps.integration.outputs.runner_hung_before_tests == 'true'",
            step["if"])
        self.assertLess(steps.index(source), steps.index(step))


class CalledWorkflowTest(unittest.TestCase):
    """The dispatched run is a way onto the Mac: it decides for itself."""

    def test_dispatch_cannot_name_a_runner_label(self):
        for name in CALLED.values():
            with self.subTest(workflow=name):
                on = load(name)["on"]
                self.assertNotIn("runs_on", on["workflow_dispatch"]["inputs"])
                self.assertEqual(
                    on["workflow_dispatch"]["inputs"]["runner"]["options"],
                    ["hosted", "self-hosted"])
                self.assertIn("runs_on", on["workflow_call"]["inputs"])

    def test_every_dispatched_run_passes_the_guard_first(self):
        for job, name in CALLED.items():
            with self.subTest(workflow=name):
                jobs = load(name)["jobs"]
                guard, main = jobs["guard"], jobs[job]
                self.assertEqual(guard["if"], "${{ inputs.runs_on == '' }}")
                self.assertEqual(guard["runs-on"], "ubuntu-latest")
                self.assertEqual(main["needs"], "guard")
                self.assertEqual(
                    main["if"],
                    "${{ !cancelled() && (needs.guard.result == 'success' || "
                    "(needs.guard.result == 'skipped' && inputs.runs_on != '')) }}")
                self.assertEqual(main["runs-on"], RUNS_ON[job])

    def test_the_guard_runs_mains_copy(self):
        for name in CALLED.values():
            with self.subTest(workflow=name):
                steps = load(name)["jobs"]["guard"]["steps"]
                run = steps[-1]["run"]
                self.assertIn("git show refs/guard/main:tool/ci/apple_runner.py", run)
                self.assertNotIn("python3 tool/ci/", run)
                self.assertNotIn("${{", run)


class QueueJobsTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.jobs = load("tests.yaml")["jobs"]

    def test_direct_and_queue_jobs_never_both_run(self):
        for job in CALLED:
            with self.subTest(job=job):
                self.assertIn("github.event_name != 'merge_group'",
                              self.jobs[job]["if"])
                queue = self.jobs[f"{job}-queue"]
                self.assertIn("github.event_name == 'merge_group'", queue["if"])
                self.assertIn("needs.changes.outputs.apple == 'true'",
                              queue["if"])
                self.assertEqual(queue["runs-on"], "ubuntu-latest")

    def test_callers_grant_what_the_guard_asks_for(self):
        # Even a skipped called job may not ask for more than its caller has.
        for job, name in CALLED.items():
            with self.subTest(job=job):
                asked = load(name)["jobs"]["guard"]["permissions"]
                granted = self.jobs[job].get("permissions", {})
                for scope, level in asked.items():
                    self.assertEqual(granted.get(scope), level, scope)

    def test_the_waiter(self):
        for job, name in CALLED.items():
            with self.subTest(job=job):
                queue = self.jobs[f"{job}-queue"]
                self.assertEqual(queue["permissions"]["actions"], "write")
                self.assertGreater(queue["timeout-minutes"], 345)
                step = next(s for s in queue["steps"] if s.get("id") == "race")
                env = step["env"]
                self.assertEqual(env["WORKFLOW"], name)
                self.assertEqual(env["REF"], "${{ github.ref }}")
                self.assertEqual(env["JOB_NAME"], job)
                self.assertEqual(env["WAIT_MINUTES"],
                                 "${{ vars.OIDC_APPLE_HOSTED_WAIT_MINUTES }}")
                output = "self_hosted" if job == "ios" else "macos_self_hosted"
                self.assertEqual(
                    env["MAC_ALLOWED"],
                    f"${{{{ needs.apple-runner.outputs.{output} }}}}")

    def test_the_winners_coverage_reaches_this_run(self):
        for job in CALLED:
            with self.subTest(job=job):
                steps = self.jobs[f"{job}-queue"]["steps"]
                down = next(s for s in steps
                            if "download-artifact" in s.get("uses", ""))
                self.assertEqual(down["with"]["run-id"],
                                 "${{ steps.race.outputs.run_id }}")
                up = next(s for s in steps
                          if "upload-artifact" in s.get("uses", ""))
                self.assertEqual(up["with"]["if-no-files-found"], "error")
                self.assertIn("integration-coverage", up["with"]["name"])
                self.assertIn(f"{job}-queue",
                              self.jobs["upload-coverage"]["needs"])
                self.assertIn(f"needs.{job}-queue.result == 'success'",
                              self.jobs["upload-coverage"]["if"])

    def test_the_gate_needs_them(self):
        with open(os.path.join(HERE, "ci_gate_policy.json")) as f:
            policy = json.load(f)
        for job in CALLED:
            with self.subTest(job=job):
                queue = f"{job}-queue"
                self.assertIn(queue, self.jobs["ci-gate"]["needs"])
                self.assertEqual(policy["skip_when_false"][queue], ["apple"])
                self.assertIn(queue, policy["groups"]["apple"])
                self.assertEqual(
                    [e for e, jobs in policy["allowed_skips"].items()
                     if job in jobs], ["merge_group"])
                self.assertEqual(
                    sorted(e for e, jobs in policy["allowed_skips"].items()
                           if queue in jobs),
                    ["pull_request", "push", "schedule", "workflow_dispatch"])


class NightlyIos27Test(unittest.TestCase):
    """tests.yaml's `ios-27`: the ios27 shard, on the nightly only."""

    @classmethod
    def setUpClass(cls):
        cls.jobs = load("tests.yaml")["jobs"]
        cls.job = cls.jobs["ios-27"]

    def test_it_runs_the_shard_on_the_nightly_only(self):
        self.assertEqual(self.job["if"],
                         "${{ github.event_name == 'schedule' && "
                         "needs.changes.outputs.code == 'true' }}")
        self.assertEqual(self.job["needs"], "changes")
        self.assertEqual(self.job["uses"],
                         "./.github/workflows/ios_integration.yaml")
        self.assertEqual(self.job["with"],
                         {"shard": "ios27", "runs_on": '"xcode-27"'})

    def test_it_can_fail_the_nightly(self):
        self.assertNotIn("continue-on-error", self.job)
        self.assertIn("ios-27", self.jobs["ci-gate"]["needs"])
        with open(os.path.join(HERE, "ci_gate_policy.json")) as f:
            policy = json.load(f)
        self.assertEqual(
            sorted(e for e, jobs in policy["allowed_skips"].items()
                   if "ios-27" in jobs),
            ["merge_group", "pull_request", "push", "workflow_dispatch"])

    def test_it_grants_what_the_guard_asks_for(self):
        asked = load("ios_integration.yaml")["jobs"]["guard"]["permissions"]
        self.assertEqual(self.job["permissions"], asked)

    def test_no_coverage_of_it_reaches_the_upload(self):
        # upload-coverage takes every *-integration-coverage artifact and does
        # not wait for this job.
        steps = load("ios_integration.yaml")["jobs"]["ios"]["steps"]
        up = next(s for s in steps
                  if "integration-coverage" in s.get("with", {}).get("name", ""))
        self.assertEqual(up["if"], "${{ inputs.shard != 'ios27' }}")

    def test_no_conformance_check_reads_its_log(self):
        # It runs no plan, and conformance_reruns.dart fails on a log without one.
        steps = load("ios_integration.yaml")["jobs"]["ios"]["steps"]
        checks = {s["name"]: s["if"] for s in steps
                  if any(f"dart run tool/{tool}" in s.get("run", "")
                         for tool in ("conformance_http.dart",
                                      "conformance_reruns.dart",
                                      "ios_sheet_runs.dart"))}
        self.assertEqual(len(checks), 3)
        for name, condition in checks.items():
            with self.subTest(name):
                self.assertTrue("inputs.shard != 'ios27'" in condition
                                or "inputs.shard == 'light'" in condition,
                                condition)


if __name__ == "__main__":
    unittest.main()
