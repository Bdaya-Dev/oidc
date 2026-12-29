"""Tests for the scripts behind tests.yaml's `changes` and `ci-gate` jobs:
ci_gate.sh (with ci_gate_policy.json), code_changed.sh and e2e_changed.sh.

Run: python3 -m unittest tool/ci/test_ci_gate.py
Needs bash, jq and git on PATH. The e2e_changed.sh token tests also need
dart, after `dart pub get` in tool/ci/dart_tokens.
"""

import json
import os
import shutil
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
GATE = os.path.join(HERE, "ci_gate.sh")
POLICY = os.path.join(HERE, "ci_gate_policy.json")
CHANGED = os.path.join(HERE, "code_changed.sh")
E2E = os.path.join(HERE, "e2e_changed.sh")
WORKFLOW = os.path.join(HERE, "..", "..", ".github", "workflows", "tests.yaml")
BASH = shutil.which("bash") or "bash"
ZERO = "0" * 40


def run(script, *args, stdin=b"", cwd=None, env=None):
    return subprocess.run([BASH, script, *args], input=stdin, cwd=cwd, env=env,
                          capture_output=True)


# Every job tests.yaml's ci-gate needs, other than `changes`.
UNIT_JOBS = [
    "unit_core", "unit_chrome", "unit_firefox", "unit_jose_chrome",
    "unit_jose_firefox", "unit_webcore_coverage", "unit_oidc_web_chrome",
    "unit_wasm", "unit_flutter", "unit_tests_coverage",
]
E2E_JOBS = ["android", "darwin-coordinator", "ios", "web", "macos", "linux", "windows"]
JOBS = UNIT_JOBS + E2E_JOBS + ["ci_selection_tests", "upload-coverage"]
SKIP_ON_PRS = ["unit_jose_chrome", "unit_jose_firefox", "unit_webcore_coverage"]
# tool/ci/job_select.py's E2E job groups, each a `changes` output.
GROUPS = {"android": ["android"], "apple": ["darwin-coordinator", "ios", "macos"],
          "linux": ["linux"], "windows": ["windows"], "web": ["web"]}


def needs(code, e2e, changes="success", groups=None, **overrides):
    """A toJSON(needs) payload as GitHub builds it: every job succeeded
    unless `overrides` says otherwise (job id -> result; use `_` for `-`).
    Each group answers like `e2e` unless `groups` says otherwise (group ->
    answer, or None to leave it out)."""
    payload = {"changes": {"result": changes, "outputs": {"selection": "{}"}}}
    if code is not None:
        payload["changes"]["outputs"]["code"] = code
    if e2e is not None:
        payload["changes"]["outputs"]["e2e"] = e2e
    for group in GROUPS:
        answer = (groups or {}).get(group, e2e)
        if answer is not None:
            payload["changes"]["outputs"][group] = answer
    for job in JOBS:
        payload[job] = {"result": overrides.get(job.replace("-", "_"), "success"), "outputs": {}}
    return payload


def skipped(*jobs):
    return {j.replace("-", "_"): "skipped" for j in jobs}


# A `gh` that answers from files in $FAKE_GH and logs each call. A missing
# file is a failed call.
FAKE_GH = """#!/usr/bin/env bash
echo "$*" >> "$FAKE_GH/calls"
case "$*" in
  "api --paginate repos/o/r/actions/runs/7/attempts/2/jobs?per_page=100")
    exec cat "$FAKE_GH/jobs" ;;
  "api repos/o/r/check-runs/"*"/annotations")
    id=${2#repos/o/r/check-runs/}
    exec cat "$FAKE_GH/${id%/annotations}" ;;
esac
exit 1
"""


def run_gate(payload, event, policy=POLICY, files=None):
    """ci_gate.sh results with a fake `gh` holding [files] (name -> text).
    Returns the process and the calls made."""
    raw = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
    with tempfile.TemporaryDirectory() as d:
        gh = os.path.join(d, "gh")
        with open(gh, "w", newline="\n") as f:
            f.write(FAKE_GH)
        os.chmod(gh, 0o755)
        for name, text in (files or {}).items():
            with open(os.path.join(d, name), "w") as f:
                f.write(text)
        env = {**os.environ, "PATH": d + os.pathsep + os.environ["PATH"],
               "FAKE_GH": d.replace("\\", "/"), "GITHUB_REPOSITORY": "o/r",
               "GITHUB_RUN_ID": "7", "GITHUB_RUN_ATTEMPT": "2"}
        r = run(GATE, "results", policy, event, stdin=raw, env=env)
        calls = os.path.join(d, "calls")
        if not os.path.exists(calls):
            return r, []
        with open(calls) as f:
            return r, f.read().splitlines()


class GateResultsTest(unittest.TestCase):
    """ci_gate.sh results with the real tool/ci/ci_gate_policy.json."""

    def gate(self, payload, event="pull_request", policy=POLICY):
        return run_gate(payload, event, policy)[0]

    def assertPasses(self, payload, event="pull_request"):
        r = self.gate(payload, event)
        self.assertEqual(r.returncode, 0, (r.stdout + r.stderr).decode())

    def assertFails(self, payload, event="pull_request", says=None):
        r = self.gate(payload, event)
        self.assertEqual(r.returncode, 1, (r.stdout + r.stderr).decode())
        if says:
            self.assertIn(says.encode(), r.stdout)

    # Passing runs.

    def test_code_change_all_success_passes_on_every_event(self):
        for event in ["pull_request", "push", "merge_group", "workflow_dispatch"]:
            with self.subTest(event=event):
                self.assertPasses(needs("true", "true"), event)

    def test_pull_request_allow_list_each_job(self):
        for job in SKIP_ON_PRS:
            with self.subTest(job=job):
                self.assertPasses(needs("true", "true", **skipped(job)))
        self.assertPasses(needs("true", "true", **skipped(*SKIP_ON_PRS)))

    def test_docs_only_run_passes(self):
        # code=false: everything but `changes` skips.
        self.assertPasses(needs("false", "false", **skipped(*JOBS)))

    def test_comment_only_run_passes(self):
        # code=true, e2e=false: unit jobs and the coverage upload run, every
        # E2E group skips.
        self.assertPasses(needs("true", "false", **skipped(*E2E_JOBS)))
        self.assertPasses(needs("true", "false", **skipped(*E2E_JOBS, *SKIP_ON_PRS)))

    def test_selected_groups_run_and_the_rest_skip(self):
        for group, jobs in GROUPS.items():
            with self.subTest(group=group):
                answers = {g: "true" if g == group else "false" for g in GROUPS}
                others = [j for g, js in GROUPS.items() if g != group for j in js]
                self.assertPasses(needs("true", "true", groups=answers, **skipped(*others)))

    def test_coverage_upload_must_run_on_a_code_change(self):
        self.assertFails(needs("true", "false", **skipped(*E2E_JOBS, "upload-coverage")),
                         says="upload-coverage was skipped although code=true")

    # Skips the policy does not allow (review mutations M12, M14).

    def test_m12_if_typo_skips_a_unit_job_on_a_code_change(self):
        # `if: needs.changes.outputs.cod == 'true'` skips unit_core always.
        self.assertFails(needs("true", "true", **skipped("unit_core")),
                         says="unit_core was skipped although code=true")

    def test_m14_dropped_needs_skips_a_job_on_a_code_change(self):
        # Without `needs: changes` the job reads an empty output and skips.
        for job in ["unit_wasm", "android", "darwin-coordinator", "upload-coverage",
                    "ci_selection_tests"]:
            with self.subTest(job=job):
                self.assertFails(needs("true", "true", **skipped(job)),
                                 says=f"{job} was skipped although")

    def test_e2e_job_skipped_with_its_group_true_fails(self):
        for group, jobs in GROUPS.items():
            for job in jobs:
                with self.subTest(job=job):
                    self.assertFails(needs("true", "true", **skipped(job)),
                                     says=f"{job} was skipped although code=true, {group}=true")

    def test_e2e_job_skipped_because_another_group_is_false_fails(self):
        # ios may skip on apple=false only; android=false does not cover it.
        self.assertFails(needs("true", "true", groups={"android": "false"}, **skipped("android", "ios")),
                         says="ios was skipped although code=true, apple=true")

    def test_unit_job_skipped_on_comment_only_change_fails(self):
        self.assertFails(needs("true", "false", **skipped(*E2E_JOBS, "unit_flutter")),
                         says="unit_flutter was skipped although code=true")

    def test_allow_list_is_pull_request_only(self):
        for event in ["push", "merge_group", "workflow_dispatch"]:
            for job in SKIP_ON_PRS:
                with self.subTest(event=event, job=job):
                    self.assertFails(needs("true", "true", **skipped(job)), event,
                                     says=f"not an allowed skip on {event}")

    # Failures and cancellations, whatever the outputs say.

    def test_failure_fails_even_where_a_skip_would_pass(self):
        self.assertFails(needs("false", "false", **skipped(*JOBS[1:]), unit_core="failure"),
                         says="unit_core ended failure")
        self.assertFails(needs("true", "false", android="failure"),
                         says="android ended failure")
        self.assertFails(needs("true", "true", groups={"web": "false"}, web="failure"),
                         says="web ended failure")

    def test_cancelled_and_unknown_results_fail(self):
        self.assertFails(needs("true", "true", ios="cancelled"), says="ios ended cancelled")
        self.assertFails(needs("true", "true", web="neutral"), says="web ended neutral")

    def test_every_bad_job_is_reported(self):
        r = self.gate(needs("true", "true", web="failure", ios="cancelled",
                            **skipped("unit_core")))
        self.assertEqual(r.returncode, 1)
        for text in [b"web ended failure", b"ios ended cancelled", b"unit_core was skipped"]:
            self.assertIn(text, r.stdout)

    # The `changes` job itself.

    def test_changes_must_succeed(self):
        for result in ["failure", "cancelled", "skipped"]:
            with self.subTest(result=result):
                self.assertFails(needs("true", "true", changes=result, **skipped(*JOBS)),
                                 says=f"changes ended {result}")

    def test_changes_missing_from_needs_fails(self):
        payload = needs("false", "false", **skipped(*JOBS))
        del payload["changes"]
        self.assertFails(payload, says="changes is not in needs")

    def test_empty_or_bad_outputs_fail(self):
        # Broken `outputs:` wiring gives empty strings; a renamed output is missing.
        for code, e2e in [("", ""), (None, None), ("true", None), (None, "false"),
                          ("false", ""), ("True", "true"), ("dart", "true"), ("true", "dart")]:
            with self.subTest(code=code, e2e=e2e):
                self.assertFails(needs(code, e2e, **skipped(*JOBS)), says="changes answered")
        for answer in [None, "", "True", "yes"]:
            for group in GROUPS:
                with self.subTest(group=group, answer=answer):
                    self.assertFails(needs("true", "true", groups={group: answer}, **skipped(*GROUPS[group])),
                                     says=f"changes answered {group}=")

    def test_data_outputs_are_not_answers(self):
        payload = needs("true", "true")
        payload["changes"]["outputs"]["selection"] = '{"mode": "pr"}'
        self.assertPasses(payload)
        payload = needs("false", "false", **skipped(*JOBS))
        del payload["changes"]["outputs"]
        self.assertFails(payload, says="changes answered")

    def test_malformed_input_fails_closed(self):
        for raw in [b"", b"not json", b"{}", b"[]", b"null",
                    json.dumps({"web": {}}).encode(),
                    json.dumps({"web": {"result": None}}).encode(),
                    json.dumps({"web": "success"}).encode()]:
            with self.subTest(raw=raw):
                r = self.gate(raw)
                self.assertEqual(r.returncode, 1, r.stdout + r.stderr)

    def test_bad_policy_fails_closed(self):
        with tempfile.TemporaryDirectory() as d:
            for text in ["", "{", "[]", '{"outputs": []}',
                         '{"outputs": ["code"], "skip_when_false": {"*": "code"}, "allowed_skips": {}}',
                         '{"outputs": ["code"], "skip_when_false": {}, "allowed_skips": []}']:
                with self.subTest(policy=text):
                    p = os.path.join(d, "p.json")
                    with open(p, "w") as f:
                        f.write(text)
                    r = self.gate(needs("true", "true"), policy=p)
                    self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
            r = self.gate(needs("true", "true"), policy=os.path.join(d, "missing.json"))
            self.assertEqual(r.returncode, 1)


NOT_ACQUIRED = ("The job was not acquired by Runner of type hosted even after "
                "multiple attempts")
CAPACITY = {"annotation_level": "notice", "message": "Due to capacity constraints"}


def failure(message):
    return {"annotation_level": "failure", "message": message}


def record(job_id, name, **changes):
    """A job record as the API gives it for a job no hosted Mac took."""
    return {"id": job_id, "name": name, "status": "completed",
            "conclusion": "cancelled", "runner_id": 0, "runner_name": "",
            "steps": [], **changes}


def passed(job_id, name):
    return record(job_id, name, conclusion="success", runner_id=5,
                  runner_name="GitHub Actions 5", steps=[{"name": "Set up job"}])


class NoMachineTest(unittest.TestCase):
    """An Apple job that got no hosted Mac, on a pull request."""

    def check(self, records, event="pull_request", notes=None, ok=False,
              files=None, **results):
        """[results] are the needs results; upload-coverage skipped, as GitHub
        does when an Apple job did not succeed."""
        results.setdefault("upload_coverage", "skipped")
        if event == "merge_group":
            results.setdefault("unit_core", "success")
        if files is None:
            files = {"jobs": json.dumps({"jobs": records})}
            for r in records:
                files[str(r["id"])] = json.dumps(
                    (notes or {}).get(r["id"], [failure(NOT_ACQUIRED), CAPACITY]))
        r, calls = run_gate(needs("true", "true", **results), event, files=files)
        out = (r.stdout + r.stderr).decode()
        self.assertEqual(r.returncode, 0 if ok else 1, out)
        return out, calls

    MACOS = [record(1, "macos / macos"),
             record(2, "macos / guard", conclusion="skipped")]
    IOS = [passed(3, "ios (heavy) / ios"), record(4, "ios (light) / ios")]

    def test_passes_with_a_warning_that_names_the_job(self):
        for result in ["cancelled", "abandoned"]:
            with self.subTest(result=result):
                out, calls = self.check(self.MACOS + self.IOS, ok=True,
                                        macos=result, ios=result)
                for name in ["macos / macos", "ios (light) / ios"]:
                    self.assertIn(f"::warning::ci-gate: {name} got no hosted runner", out)
                self.assertNotIn("ios (heavy) / ios got", out)
                self.assertNotIn("::error::", out)
                self.assertEqual(len(calls), 3)

    def test_the_job_list_may_come_in_pages(self):
        files = {"jobs": "".join(json.dumps({"jobs": [r]}) for r in self.IOS),
                 "4": json.dumps([failure(NOT_ACQUIRED)])}
        self.check([], files=files, ok=True, ios="cancelled")

    def test_other_events_fail_as_before_and_read_nothing(self):
        for event in ["push", "merge_group", "schedule", "workflow_dispatch"]:
            with self.subTest(event=event):
                out, calls = self.check(self.MACOS, event, macos="abandoned")
                self.assertIn("macos ended abandoned", out)
                self.assertEqual(calls, [])

    def test_only_the_not_acquired_annotation_proves_it(self):
        for notes in [[failure("The run was canceled by @someone.")],
                      [failure("Canceling since a higher priority waiting request exists")],
                      [failure(NOT_ACQUIRED), failure("Process completed with exit code 1.")],
                      [{"annotation_level": "notice", "message": NOT_ACQUIRED}],
                      [CAPACITY], [], {}]:
            with self.subTest(notes=notes):
                out, _ = self.check(self.MACOS, notes={1: notes}, macos="cancelled")
                self.assertIn("macos ended cancelled", out)

    def test_a_job_that_had_a_runner_or_a_step_fails(self):
        for changes in [{"runner_id": 22}, {"runner_name": "bdaya-mac-oidc-1"},
                        {"steps": [{"name": "Set up job"}]}, {"steps": None},
                        {"conclusion": "failure"}, {"conclusion": None},
                        {"status": "in_progress"}]:
            with self.subTest(changes=changes):
                out, _ = self.check([record(1, "macos / macos", **changes)],
                                    macos="cancelled")
                self.assertIn("macos ended cancelled", out)

    def test_one_failed_leg_fails(self):
        legs = [record(3, "ios (heavy) / ios", conclusion="failure", runner_id=5,
                       runner_name="GitHub Actions 5", steps=[{"name": "Test"}]),
                record(4, "ios (light) / ios")]
        for result in ["failure", "cancelled", "abandoned"]:
            with self.subTest(result=result):
                out, _ = self.check(legs, ios=result)
                self.assertIn(f"ios ended {result}", out)

    def test_one_cancelled_leg_fails_although_the_other_got_no_runner(self):
        out, _ = self.check([record(3, "ios (heavy) / ios"), record(4, "ios (light) / ios")],
                            notes={3: [failure("The run was canceled by @someone.")]},
                            ios="cancelled")
        self.assertIn("ios ended cancelled", out)

    def test_a_record_that_cannot_be_read_fails(self):
        jobs = json.dumps({"jobs": self.MACOS})
        for files in [{}, {"jobs": "not json"}, {"jobs": "{}"}, {"jobs": jobs},
                      {"jobs": jobs, "1": "not json"}]:
            with self.subTest(files=files):
                out, _ = self.check([], files=files, macos="cancelled")
                self.assertIn("macos ended cancelled", out)

    def test_a_job_without_a_record_fails(self):
        # `ios-queue` records are not `ios` records.
        for records in [[], [record(1, "ios-queue (light)")],
                        [passed(1, "ios (heavy) / ios")]]:
            with self.subTest(records=records):
                out, _ = self.check(records, ios="cancelled")
                self.assertIn("ios ended cancelled", out)

    def test_only_the_listed_jobs_are_forgiven(self):
        for job in ["linux", "darwin-coordinator", "unit_core", "upload-coverage"]:
            with self.subTest(job=job):
                out, calls = self.check([record(1, job)],
                                        **{job.replace("-", "_"): "cancelled"})
                self.assertIn(f"{job} ended cancelled", out)
                self.assertEqual(calls, [])

    def test_the_rest_of_the_run_still_counts(self):
        out, _ = self.check(self.MACOS + [record(3, "ios (light) / ios", runner_id=5)],
                            macos="cancelled", ios="cancelled", linux="failure")
        self.assertIn("linux ended failure", out)
        self.assertIn("ios ended cancelled", out)
        self.assertNotIn("macos ended", out)

    def test_another_unexplained_skip_is_not_forgiven(self):
        out, _ = self.check(self.MACOS, macos="cancelled", unit_core="skipped")
        self.assertIn("unit_core was skipped although", out)
        self.assertNotIn("upload-coverage was skipped", out)

    def test_nothing_forgiven_keeps_the_coverage_upload_required(self):
        out, _ = self.check(self.MACOS, notes={1: []}, macos="cancelled")
        self.assertIn("upload-coverage was skipped", out)


class GateCoverageTest(unittest.TestCase):
    POLICY = {"outputs": ["code"], "skip_when_false": {"*": ["code"]},
              "allowed_skips": {"pull_request": ["a"]}}

    def coverage(self, jobs, policy=None):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "policy.json")
            with open(p, "w") as f:
                json.dump(policy or self.POLICY, f)
            return run(GATE, "coverage", p, "ci-gate", stdin=json.dumps(jobs).encode())

    def jobs(self, **gate):
        return {"changes": {"outputs": {"code": "x"}}, "a": {"needs": "changes"},
                "ci-gate": {"if": "always()", "needs": ["changes", "a"], **gate}}

    def test_complete_gate_passes(self):
        r = self.coverage(self.jobs())
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_expression_syntax_for_always_passes(self):
        r = self.coverage(self.jobs(**{"if": "${{ always() }}"}))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_job_missing_from_needs_fails(self):
        jobs = self.jobs()
        jobs["new_job"] = {}
        r = self.coverage(jobs)
        self.assertEqual(r.returncode, 1)
        self.assertIn(b"missing from needs: new_job", r.stdout)

    def test_gate_without_always_fails(self):
        for cond in [None, "success()", "always() && false", True]:
            with self.subTest(cond=cond):
                jobs = self.jobs()
                if cond is None:
                    del jobs["ci-gate"]["if"]
                else:
                    jobs["ci-gate"]["if"] = cond
                r = self.coverage(jobs)
                self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
                self.assertIn(b"if: must be always()", r.stdout)

    def test_policy_outputs_must_match_changes_outputs(self):
        jobs = self.jobs()
        jobs["changes"]["outputs"]["apple"] = "x"
        r = self.coverage(jobs)
        self.assertEqual(r.returncode, 1)
        self.assertIn(b"differ from the changes outputs", r.stdout)

    def test_policy_naming_unknown_job_or_output_fails(self):
        for policy, text in [
            ({**self.POLICY, "allowed_skips": {"pull_request": ["gone"]}}, b"unknown job gone"),
            ({**self.POLICY, "no_machine": {"jobs": ["gone"]}}, b"unknown job gone"),
            ({**self.POLICY, "no_machine": {"skips": ["gone"]}}, b"unknown job gone"),
            ({**self.POLICY, "skip_when_false": {"*": ["code"], "gone": ["code"]}}, b"unknown job gone"),
            ({**self.POLICY, "skip_when_false": {"*": ["code"], "a": ["e2e"]}}, b"unknown output e2e"),
        ]:
            with self.subTest(policy=policy):
                r = self.coverage(self.jobs(), policy)
                self.assertEqual(r.returncode, 1)
                self.assertIn(text, r.stdout)

    GROUPED = {"outputs": ["code", "g"], "data_outputs": ["d"],
               "skip_when_false": {"*": ["code"], "a": ["g"]}, "groups": {"g": ["a"]},
               "no_group": ["u"], "allowed_skips": {}}

    def grouped_jobs(self):
        return {"changes": {"outputs": {"code": "x", "g": "x", "d": "x"}}, "a": {"needs": "changes"},
                "u": {"needs": "changes"}, "ci-gate": {"if": "always()", "needs": ["changes", "a", "u"]}}

    def test_groups_and_data_outputs_pass(self):
        r = self.coverage(self.grouped_jobs(), self.GROUPED)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_data_output_missing_from_policy_fails(self):
        r = self.coverage(self.grouped_jobs(), {**self.GROUPED, "data_outputs": []})
        self.assertEqual(r.returncode, 1)
        self.assertIn(b"differ from the changes outputs", r.stdout)

    def test_bad_groups_fail(self):
        jobs = self.grouped_jobs()
        jobs["b"] = {"needs": "changes"}
        jobs["ci-gate"]["needs"].append("b")
        for policy, text in [
            ({**self.GROUPED, "groups": {"h": ["a"]}}, b"policy group h is not an output"),
            ({**self.GROUPED, "groups": {"g": ["gone"]}}, b"policy group g names unknown job gone"),
            ({**self.GROUPED, "skip_when_false": {"*": ["code"]}},
             b'a is in group g, so skip_when_false must be ["g"], is []'),
            ({**self.GROUPED, "skip_when_false": {"*": ["code"], "a": ["g", "code"]}},
             b'a is in group g, so skip_when_false must be ["g"]'),
            ({**self.GROUPED, "outputs": ["code", "g", "h"], "groups": {"g": ["a"], "h": ["a"]},
              "skip_when_false": {"*": ["code"], "a": ["g"]}}, b"job a is in more than one group"),
            ({**self.GROUPED, "no_group": ["gone"]}, b"policy names unknown job gone"),
        ]:
            with self.subTest(policy=policy):
                r = self.coverage(jobs, policy)
                self.assertEqual(r.returncode, 1, r.stdout)
                self.assertIn(text, r.stdout)

    def test_bad_optional_policy_keys_fail_closed(self):
        for key, value in [("data_outputs", "d"), ("no_group", [1]), ("groups", []), ("groups", {"g": "a"})]:
            with self.subTest(key=key, value=value):
                r = self.coverage(self.grouped_jobs(), {**self.GROUPED, key: value})
                self.assertEqual(r.returncode, 1)
                self.assertIn(b"is not a valid policy", r.stdout)

    def test_missing_gate_or_changes_job_fails(self):
        self.assertEqual(self.coverage({"a": {}}).returncode, 1)
        jobs = self.jobs()
        del jobs["changes"]
        self.assertEqual(self.coverage(jobs).returncode, 1)

    def test_this_repo_tests_yaml_is_covered(self):
        yq = shutil.which("yq")
        if yq is None:
            self.skipTest("yq not on PATH; the ci-gate job checks this itself")
        jobs = subprocess.run([yq, "-o=json", ".jobs", WORKFLOW], capture_output=True, check=True)
        r = run(GATE, "coverage", POLICY, "ci-gate", stdin=jobs.stdout)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


class CodeChangedStdinTest(unittest.TestCase):
    def decide(self, *paths):
        raw = b"".join(p.encode() + b"\0" for p in paths)
        r = run(CHANGED, "--stdin", stdin=raw)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip().decode()

    def test_docs_only_is_false(self):
        self.assertEqual(self.decide("README.md", "packages/oidc/CHANGELOG.md",
                                     "docs/guides/web.md"), "false")

    def test_any_code_is_true(self):
        self.assertEqual(self.decide("README.md", "packages/oidc/lib/oidc.dart"), "true")

    def test_non_markdown_docs_files_are_code(self):
        # Same as the old `**.md` rule: only Markdown was ignored.
        for path in ["mkdocs.yml", "docs/img/a.png", "README.MD", "notes.mdx",
                     ".github/workflows/tests.yaml"]:
            with self.subTest(path=path):
                self.assertEqual(self.decide(path), "true")

    def test_odd_names_are_read_whole(self):
        self.assertEqual(self.decide('a "quoted" name.md', "tab\there.md",
                                     "new\nline.md", "back\\slash.md", "ü.md"), "false")
        # One path; a newline-separated reader would see lib/a.dart as code.
        self.assertEqual(self.decide("lib/a.dart\nx.md"), "false")

    def test_last_path_without_terminator_is_read(self):
        r = run(CHANGED, "--stdin", stdin=b"README.md\0lib/a.dart")
        self.assertEqual(r.stdout.strip(), b"true")

    def test_empty_list_runs_the_tests(self):
        self.assertEqual(self.decide(), "true")


class GitRepo:
    """A throwaway repository whose commits are built with plumbing, so names
    that Windows cannot store on disk (tab, `"`, newline) work on every OS.
    Each commit holds exactly the files given and has the previous commit as
    its parent."""

    def __init__(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.path = self.tmp.name
        self.git("init", "-q", ".")
        self.commits = {}

    def git(self, *args, stdin=None, env=None):
        return subprocess.run(
            # protectNTFS (on by default on Windows) silently drops the
            # names below that NTFS cannot store.
            ["git", "-c", "user.name=t", "-c", "user.email=t@t",
             "-c", "core.protectNTFS=false", *args],
            cwd=self.path, input=stdin, env=env, capture_output=True, check=True).stdout

    def commit(self, name, files):
        env = dict(os.environ, GIT_INDEX_FILE=os.path.join(self.path, ".git", "index-" + name))
        entries = b""
        for path, content in files.items():
            blob = self.git("hash-object", "-w", "--stdin", stdin=content.encode()).strip()
            entries += b"100644 " + blob + b"\t" + path.encode() + b"\0"
        self.git("update-index", "--add", "-z", "--index-info", stdin=entries, env=env)
        tree = self.git("write-tree", env=env).strip().decode()
        stored = self.git("ls-tree", "-r", "-z", "--name-only", tree).split(b"\0")[:-1]
        assert sorted(stored) == sorted(p.encode() for p in files), (name, stored)
        parent = ["-p", self.commits[list(self.commits)[-1]]] if self.commits else []
        self.commits[name] = self.git("commit-tree", tree, *parent, "-m", name).strip().decode()
        return self.commits[name]


class CodeChangedGitTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.repo = GitRepo()
        r = cls.repo
        r.commit("base", {"lib/a.dart": "a", "README.md": "r"})
        r.commit("docs", {"lib/a.dart": "a", "README.md": "r2", "docs/x.md": "x"})
        r.commit("code", {"lib/a.dart": "a2", "README.md": "r2", "docs/x.md": "x"})
        # git quotes these three names without -z; a quoted name ends in `"`.
        r.commit("odd", {"lib/a.dart": "a2", "README.md": "r2", "docs/x.md": "x",
                         'say "hi".md': "q", "tab\there.md": "t", "new\nline.md": "n"})
        # Renaming code to Markdown must still count the old path.
        r.commit("rename", {"lib/a.md": "a2", "README.md": "r2", "docs/x.md": "x",
                            'say "hi".md': "q", "tab\there.md": "t", "new\nline.md": "n"})

    @classmethod
    def tearDownClass(cls):
        cls.repo.tmp.cleanup()

    def decide(self, *revs):
        r = run(CHANGED, *revs, cwd=self.repo.path)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip().decode()

    def test_docs_only_commit_is_false(self):
        c = self.repo.commits
        self.assertEqual(self.decide(c["base"], c["docs"]), "false")

    def test_three_dot_range_with_code_is_true(self):
        c = self.repo.commits
        self.assertEqual(self.decide(f'{c["base"]}...{c["code"]}'), "true")

    def test_quoted_names_are_markdown(self):
        c = self.repo.commits
        self.assertEqual(self.decide(c["code"], c["odd"]), "false")

    def test_rename_to_markdown_is_true(self):
        c = self.repo.commits
        self.assertEqual(self.decide(c["odd"], c["rename"]), "true")

    def test_unclear_inputs_run_the_tests(self):
        c = self.repo.commits
        for revs in [(), ("",), ("", ""), (ZERO, c["code"]), (f"{ZERO}...{c['code']}",),
                     ("0123456789abcdef0123456789abcdef01234567", c["code"]),
                     (c["code"], c["code"])]:
            with self.subTest(revs=revs):
                self.assertEqual(self.decide(*revs), "true")


DART_BASE = """/// Docs.
library;

// A comment.
int answer() => 42;
"""
DART_COMMENTS = """/// Docs, reworded.
///
/// More docs.
library;

/* A block comment. */
int answer() =>
    42; // trailing
"""
DART_CODE = DART_BASE.replace("42", "43")


class E2EChangedTest(unittest.TestCase):
    """e2e_changed.sh over real `git diff`s. The `tokens` cases run the real
    Dart tool; the stub cases check how the script reacts to each exit code."""

    @classmethod
    def setUpClass(cls):
        cls.repo = GitRepo()
        r = cls.repo
        r.commit("base", {"lib/a.dart": DART_BASE, "lib/b.dart": DART_BASE,
                          "README.md": "r", "docs/img.png": "png"})
        r.commit("docs", {"lib/a.dart": DART_BASE, "lib/b.dart": DART_BASE,
                          "README.md": "r2", "docs/img.png": "png2", "docs/new.md": "n"})
        r.commit("comments", {"lib/a.dart": DART_COMMENTS, "lib/b.dart": DART_BASE,
                              "README.md": "r2", "docs/img.png": "png2", "docs/new.md": "n"})
        r.commit("code", {"lib/a.dart": DART_COMMENTS, "lib/b.dart": DART_CODE,
                          "README.md": "r2", "docs/img.png": "png2", "docs/new.md": "n"})
        r.commit("broken", {"lib/a.dart": DART_COMMENTS, "lib/b.dart": "int f( {",
                            "README.md": "r2", "docs/img.png": "png2", "docs/new.md": "n"})
        tab = "lib/tab\there.dart"
        r.commit("odd_base", {tab: DART_BASE, "README.md": "r2"})
        r.commit("odd", {tab: DART_COMMENTS, "README.md": "r3"})
        r.commit("added", {tab: DART_COMMENTS, "README.md": "r3", "lib/c.dart": DART_BASE})
        r.commit("deleted", {"README.md": "r3", "lib/c.dart": DART_BASE})
        r.commit("renamed", {"README.md": "r3", "lib/d.dart": DART_BASE})
        r.commit("pubspec", {"README.md": "r3", "lib/d.dart": DART_BASE, "pubspec.yaml": "x"})
        cls.stubs = tempfile.TemporaryDirectory()

    @classmethod
    def tearDownClass(cls):
        cls.repo.tmp.cleanup()
        cls.stubs.cleanup()

    def decide(self, mode, a, b, stub_exit=None):
        env = None
        if stub_exit is not None:
            stub = os.path.join(self.stubs.name, f"stub{stub_exit}.sh")
            record = stub + ".args"
            with open(stub, "w", newline="\n") as f:
                f.write("#!/usr/bin/env bash\n"
                        f"for p in \"$@\"; do cat \"$p\"; printf '\\0'; done > '{record}'\n"
                        f"exit {stub_exit}\n")
            os.chmod(stub, 0o755)
            env = dict(os.environ, SAME_TOKENS=stub)
        c = self.repo.commits
        r = run(E2E, mode, c.get(a, a), c.get(b, b), cwd=self.repo.path, env=env)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip().decode()

    def test_docs_only_is_false_in_both_modes(self):
        # *.md and every file under docs/, Markdown or not.
        self.assertEqual(self.decide("paths", "base", "docs"), "false")
        self.assertEqual(self.decide("tokens", "base", "docs"), "false")

    def test_modified_dart_needs_a_token_check(self):
        self.assertEqual(self.decide("paths", "docs", "comments"), "dart")
        self.assertEqual(self.decide("paths", "comments", "code"), "dart")

    def test_comment_only_dart_change_is_false(self):
        self.assertEqual(self.decide("tokens", "docs", "comments"), "false")
        self.assertEqual(self.decide("tokens", "base", "comments"), "false")

    def test_dart_code_change_is_true(self):
        self.assertEqual(self.decide("tokens", "comments", "code"), "true")
        self.assertEqual(self.decide("tokens", "base", "code"), "true")

    def test_unparsable_dart_is_true(self):
        self.assertEqual(self.decide("tokens", "comments", "broken"), "true")

    def test_odd_dart_name_is_compared(self):
        self.assertEqual(self.decide("paths", "odd_base", "odd"), "dart")
        self.assertEqual(self.decide("tokens", "odd_base", "odd"), "false")

    def test_added_deleted_renamed_dart_and_other_paths_are_true(self):
        for a, b in [("odd", "added"), ("added", "deleted"), ("deleted", "renamed"),
                     ("renamed", "pubspec")]:
            for mode in ["paths", "tokens"]:
                with self.subTest(a=a, b=b, mode=mode):
                    self.assertEqual(self.decide(mode, a, b), "true")

    def test_comparison_exit_codes(self):
        self.assertEqual(self.decide("tokens", "docs", "comments", stub_exit=0), "false")
        for code in [1, 2, 127]:
            with self.subTest(code=code):
                self.assertEqual(self.decide("tokens", "docs", "comments", stub_exit=code), "true")

    def test_comparison_gets_the_base_and_head_blobs(self):
        self.decide("tokens", "odd_base", "odd", stub_exit=0)
        with open(os.path.join(self.stubs.name, "stub0.sh.args"), "rb") as f:
            self.assertEqual(f.read().split(b"\0")[:-1],
                             [DART_BASE.encode(), DART_COMMENTS.encode()])

    def test_unclear_inputs_are_true(self):
        for mode in ["paths", "tokens"]:
            for a, b in [("", "code"), ("base", ""), (ZERO, "code"),
                         ("0123456789abcdef0123456789abcdef01234567", "code"),
                         ("code", "code")]:
                with self.subTest(mode=mode, a=a, b=b):
                    self.assertEqual(self.decide(mode, a, b), "true")

    def test_bad_mode_exits_2(self):
        r = run(E2E, "both", "a", "b", cwd=self.repo.path)
        self.assertEqual(r.returncode, 2)


if __name__ == "__main__":
    unittest.main()
