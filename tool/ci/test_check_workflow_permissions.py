"""Tests the check that every workflow job states its token permissions.

Run: python3 -m unittest tool/ci/test_check_workflow_permissions.py
"""

import contextlib
import io
import os
import pathlib
import sys
import tempfile
import unittest
from unittest import mock

import yaml

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_workflow_permissions as check  # noqa: E402


def errors(text):
    return check.errors(yaml.safe_load(text), "w.yaml")


class PermissionsTest(unittest.TestCase):
    def test_a_job_with_neither_is_reported(self):
        found = errors("jobs: {a: {runs-on: x}, b: {permissions: {}}}")
        self.assertEqual(len(found), 1)
        self.assertIn("w.yaml: job `a`", found[0])

    def test_the_workflow_or_the_job_may_state_them(self):
        self.assertEqual(errors("permissions: {}\njobs: {a: {}}"), [])
        self.assertEqual(errors("permissions: read-all\njobs: {a: {}}"), [])
        self.assertEqual(
            errors("jobs: {a: {permissions: {contents: read}}}"), [])

    def test_a_reusable_call_needs_them_too(self):
        self.assertTrue(errors("jobs: {a: {uses: ./x.yaml}}"))

    def test_an_empty_key_states_nothing(self):
        self.assertTrue(errors("permissions:\njobs: {a: {}}"))

    def test_write_all_is_refused(self):
        self.assertTrue(errors("permissions: write-all\njobs: {a: {}}"))
        self.assertTrue(errors("jobs: {a: {permissions: write-all}}"))

    def test_every_job_is_checked(self):
        found = errors("jobs: {a: {permissions: {}}, b: {}}")
        self.assertEqual(len(found), 1)
        self.assertIn("job `b`", found[0])

    def test_both_extensions_are_read_and_a_finding_fails_the_run(self):
        with tempfile.TemporaryDirectory() as d:
            for name in ("a.yml", "b.yaml"):
                pathlib.Path(d, name).write_text("jobs: {j: {}}", encoding="utf-8")
            out = io.StringIO()
            with mock.patch.object(check, "WORKFLOWS", pathlib.Path(d)), \
                    contextlib.redirect_stdout(out), \
                    self.assertRaises(SystemExit) as stopped:
                check.main()
        self.assertEqual(stopped.exception.code, 1)
        lines = out.getvalue().splitlines()
        self.assertEqual([x.removeprefix("::error::").split(":")[0] for x in lines],
                         ["a.yml", "b.yaml"])
        self.assertTrue(all(x.startswith("::error::") for x in lines))

    def test_a_key_given_twice_is_reported(self):
        # A plain load keeps the second block and passes.
        with tempfile.TemporaryDirectory() as d:
            pathlib.Path(d, "a.yaml").write_text(
                "permissions: {}\nenv: {}\npermissions: {}\njobs: {j: {}}\n",
                encoding="utf-8")
            with mock.patch.object(check, "WORKFLOWS", pathlib.Path(d)):
                self.assertEqual(check.repository_errors(), [
                    "a.yaml: duplicate key 'permissions' on line 3"])

    def test_the_default_directory_is_the_repositorys_workflows(self):
        self.assertTrue((check.WORKFLOWS / "tests.yaml").is_file())

    def test_the_repository_passes(self):
        self.assertEqual(check.repository_errors(), [])


if __name__ == "__main__":
    unittest.main()
