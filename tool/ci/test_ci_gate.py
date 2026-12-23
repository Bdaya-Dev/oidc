"""Tests for ci_gate.sh and code_changed.sh, the scripts behind tests.yaml's
`changes` and `ci-gate` jobs.

Run: python3 -m unittest tool/ci/test_ci_gate.py
Needs bash, jq and git on PATH.
"""

import json
import os
import shutil
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
GATE = os.path.join(HERE, "ci_gate.sh")
CHANGED = os.path.join(HERE, "code_changed.sh")
BASH = shutil.which("bash") or "bash"
ZERO = "0" * 40


def run(script, *args, stdin=b""):
    return subprocess.run([BASH, script, *args], input=stdin, capture_output=True)


def needs(**results):
    """A toJSON(needs) payload: job id -> result (outputs left empty)."""
    return {job: {"result": r, "outputs": {}} for job, r in results.items()}


# Every job tests.yaml's ci-gate needs, all green: the shape of a code PR.
ALL_JOBS = [
    "changes", "unit_core", "unit_chrome", "unit_firefox", "unit_jose_chrome",
    "unit_jose_firefox", "unit_webcore_coverage", "unit_oidc_web_chrome",
    "unit_wasm", "unit_flutter", "unit_tests_coverage", "android",
    "darwin-coordinator", "ios", "web", "macos", "linux", "windows",
    "upload-coverage",
]


class GateResultsTest(unittest.TestCase):
    def gate(self, payload):
        raw = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
        return run(GATE, "results", stdin=raw)

    def test_all_success_passes(self):
        r = self.gate(needs(**{j: "success" for j in ALL_JOBS}))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_one_skipped_passes(self):
        # The jose and webcore jobs skip on every pull request by design.
        results = {j: "success" for j in ALL_JOBS}
        results["unit_jose_chrome"] = "skipped"
        r = self.gate(needs(**results))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_one_failure_fails_and_names_it(self):
        results = {j: "success" for j in ALL_JOBS}
        results["android"] = "failure"
        # A failure upstream skips the coverage upload; the failure still wins.
        results["upload-coverage"] = "skipped"
        r = self.gate(needs(**results))
        self.assertEqual(r.returncode, 1)
        self.assertIn(b"::error::ci-gate: android ended failure", r.stdout)
        self.assertNotIn(b"upload-coverage ended", r.stdout)

    def test_one_cancelled_fails_and_names_it(self):
        results = {j: "success" for j in ALL_JOBS}
        results["ios"] = "cancelled"
        r = self.gate(needs(**results))
        self.assertEqual(r.returncode, 1)
        self.assertIn(b"::error::ci-gate: ios ended cancelled", r.stdout)

    def test_docs_only_run_passes(self):
        # `changes` said "no code": it succeeded and every test job skipped.
        payload = needs(**{j: "skipped" for j in ALL_JOBS})
        payload["changes"] = {"result": "success", "outputs": {"code": "false"}}
        r = self.gate(payload)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_failed_filter_fails_even_though_everything_else_skipped(self):
        payload = needs(**{j: "skipped" for j in ALL_JOBS})
        payload["changes"] = {"result": "failure", "outputs": {}}
        r = self.gate(payload)
        self.assertEqual(r.returncode, 1)
        self.assertIn(b"changes ended failure", r.stdout)

    def test_unknown_result_fails(self):
        r = self.gate(needs(changes="success", web="neutral"))
        self.assertEqual(r.returncode, 1)
        self.assertIn(b"web ended neutral", r.stdout)

    def test_every_bad_job_is_reported(self):
        r = self.gate(needs(changes="success", web="failure", ios="cancelled"))
        self.assertEqual(r.returncode, 1)
        self.assertIn(b"web ended failure", r.stdout)
        self.assertIn(b"ios ended cancelled", r.stdout)

    def test_malformed_input_fails_closed(self):
        for raw in [b"", b"not json", b"{}", b"[]", b"null",
                    json.dumps({"web": {}}).encode(),
                    json.dumps({"web": {"result": None}}).encode(),
                    json.dumps({"web": "success"}).encode()]:
            with self.subTest(raw=raw):
                r = self.gate(raw)
                self.assertEqual(r.returncode, 1, r.stdout + r.stderr)


class GateCoverageTest(unittest.TestCase):
    def coverage(self, jobs):
        return run(GATE, "coverage", "ci-gate", stdin=json.dumps(jobs).encode())

    def test_gate_needing_every_job_passes(self):
        jobs = {"a": {}, "b": {"needs": "a"},
                "ci-gate": {"if": "always()", "needs": ["a", "b"]}}
        r = self.coverage(jobs)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_expression_syntax_for_always_passes(self):
        jobs = {"a": {}, "ci-gate": {"if": "${{ always() }}", "needs": "a"}}
        r = self.coverage(jobs)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_job_missing_from_needs_fails(self):
        jobs = {"a": {}, "new_job": {},
                "ci-gate": {"if": "always()", "needs": ["a"]}}
        r = self.coverage(jobs)
        self.assertEqual(r.returncode, 1)
        self.assertIn(b"missing from needs: new_job", r.stdout)

    def test_gate_without_always_fails(self):
        for cond in [None, "success()", "always() && false", True]:
            with self.subTest(cond=cond):
                gate = {"needs": ["a"]}
                if cond is not None:
                    gate["if"] = cond
                r = self.coverage({"a": {}, "ci-gate": gate})
                self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
                self.assertIn(b"if: must be always()", r.stdout)

    def test_missing_gate_job_fails(self):
        r = self.coverage({"a": {}})
        self.assertEqual(r.returncode, 1)

    def test_this_repo_tests_yaml_is_covered(self):
        yq = shutil.which("yq")
        if yq is None:
            self.skipTest("yq not on PATH; the ci-gate job checks this itself")
        wf = os.path.join(HERE, "..", "..", ".github", "workflows", "tests.yaml")
        jobs = subprocess.run([yq, "-o=json", ".jobs", wf], capture_output=True, check=True)
        r = run(GATE, "coverage", "ci-gate", stdin=jobs.stdout)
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


class CodeChangedGitTest(unittest.TestCase):
    """Real `git diff` calls on commits built with plumbing, so names that
    Windows cannot store on disk (tab, `"`, newline) work on every OS."""

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.repo = cls.tmp.name
        cls.git("init", "-q", ".")
        cls.commits = {}
        cls.commit("base", {"lib/a.dart": "a", "README.md": "r"})
        cls.commit("docs", {"lib/a.dart": "a", "README.md": "r2", "docs/x.md": "x"})
        cls.commit("code", {"lib/a.dart": "a2", "README.md": "r2", "docs/x.md": "x"})
        # git quotes these three names without -z; a quoted name ends in `"`.
        cls.commit("odd", {"lib/a.dart": "a2", "README.md": "r2", "docs/x.md": "x",
                           'say "hi".md': "q", "tab\there.md": "t", "new\nline.md": "n"})
        # Renaming code to Markdown must still count the old path.
        cls.commit("rename", {"lib/a.md": "a2", "README.md": "r2", "docs/x.md": "x",
                              'say "hi".md': "q", "tab\there.md": "t", "new\nline.md": "n"})

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    @classmethod
    def git(cls, *args, stdin=None, env=None):
        return subprocess.run(
            # protectNTFS (on by default on Windows) silently drops the
            # names below that NTFS cannot store.
            ["git", "-c", "user.name=t", "-c", "user.email=t@t",
             "-c", "core.protectNTFS=false", *args],
            cwd=cls.repo, input=stdin, env=env, capture_output=True, check=True).stdout

    @classmethod
    def commit(cls, name, files):
        # A fresh index per commit holds exactly `files`.
        env = dict(os.environ, GIT_INDEX_FILE=os.path.join(cls.repo, ".git", "index-" + name))
        entries = b""
        for path, content in files.items():
            blob = cls.git("hash-object", "-w", "--stdin", stdin=content.encode()).strip()
            entries += b"100644 " + blob + b"\t" + path.encode() + b"\0"
        cls.git("update-index", "--add", "-z", "--index-info", stdin=entries, env=env)
        tree = cls.git("write-tree", env=env).strip().decode()
        stored = cls.git("ls-tree", "-r", "-z", "--name-only", tree).split(b"\0")[:-1]
        assert sorted(stored) == sorted(p.encode() for p in files), (name, stored)
        parent = ["-p", cls.commits[list(cls.commits)[-1]]] if cls.commits else []
        sha = cls.git("commit-tree", tree, *parent, "-m", name).strip().decode()
        cls.commits[name] = sha

    def decide(self, *revs):
        r = subprocess.run([BASH, CHANGED, *revs], cwd=self.repo, capture_output=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip().decode()

    def test_docs_only_commit_is_false(self):
        c = self.commits
        self.assertEqual(self.decide(c["base"], c["docs"]), "false")

    def test_three_dot_range_with_code_is_true(self):
        c = self.commits
        self.assertEqual(self.decide(f'{c["base"]}...{c["code"]}'), "true")

    def test_quoted_names_are_markdown(self):
        c = self.commits
        self.assertEqual(self.decide(c["code"], c["odd"]), "false")

    def test_rename_to_markdown_is_true(self):
        c = self.commits
        self.assertEqual(self.decide(c["odd"], c["rename"]), "true")

    def test_unclear_inputs_run_the_tests(self):
        c = self.commits
        for revs in [(), ("",), (ZERO, c["code"]), (f"{ZERO}...{c['code']}",),
                     ("0123456789abcdef0123456789abcdef01234567", c["code"]),
                     (c["code"], c["code"])]:
            with self.subTest(revs=revs):
                self.assertEqual(self.decide(*revs), "true")


if __name__ == "__main__":
    unittest.main()
