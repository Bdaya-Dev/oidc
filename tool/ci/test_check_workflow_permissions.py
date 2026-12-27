"""Tests the check that every workflow job states its token permissions.

Run: python3 -m unittest tool/ci/test_check_workflow_permissions.py
"""

import os
import sys
import unittest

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

    def test_the_repository_passes(self):
        self.assertEqual(check.repository_errors(), [])


if __name__ == "__main__":
    unittest.main()
