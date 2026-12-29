"""Tests for check_test_reports.py, and that no browser job is given a test file
without a test for the browser."""

import json
import os
import pathlib
import re
import shutil
import sys
import tempfile
import textwrap
import unittest
from unittest import mock

import yaml

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import check_test_reports as checker

REPO = pathlib.Path(__file__).resolve().parents[2]
PATTERN = "packages/{package}/build/test-reports/vm*.json"
XML_PATTERN = "results/*.xml"


def events(*results, success=True, done=True):
    """A JSON reporter stream with one test per (result, hidden, skipped)."""
    out = [{"type": "start", "protocolVersion": "0.1.1"}]
    for i, (result, hidden, skipped) in enumerate(results, 1):
        out.append({"type": "testStart", "test": {"id": i, "name": f"t{i}"}})
        out.append({"type": "testDone", "testID": i, "result": result,
                    "hidden": hidden, "skipped": skipped})
    if done:
        out.append({"type": "done", "success": success})
    return "".join(json.dumps(e) + "\n" for e in out)


PASS = ("success", False, False)
LOADING = ("success", True, False)
SKIP = ("success", False, True)


def junit(body, **attrs):
    attributes = "".join(f' {k}="{v}"' for k, v in attrs.items())
    return f'<?xml version="1.0"?>\n<testsuite name="s"{attributes}>{body}</testsuite>\n'


class Base(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = pathlib.Path(tmp.name)

    def write(self, path, text):
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text, encoding="utf-8")

    def report(self, package, text, name="vm.json"):
        self.write(f"packages/{package}/build/test-reports/{name}", text)

    def problems(self, packages, pattern=PATTERN):
        return checker.check(self.root, packages, [pattern])[0]

    def assert_problem(self, packages, needle, pattern=PATTERN):
        found = self.problems(packages, pattern)
        self.assertTrue(any(needle in p for p in found), found)


class DartJson(Base):
    def test_passing_report_is_accepted(self):
        self.report("a", events(LOADING, PASS, SKIP))
        problems, counts = checker.check(self.root, ["a"], [PATTERN])
        self.assertEqual(problems, [])
        self.assertEqual(sum(c.executed for c in counts), 1)

    def test_package_without_a_report_fails(self):
        self.report("a", events(PASS))
        self.assert_problem(["a", "b"], "no report")

    def test_no_expected_packages_fails(self):
        self.assert_problem([], "no expected packages")

    def test_zero_tests_fails(self):
        self.report("a", events())
        self.assert_problem(["a"], "0 tests")

    def test_only_hidden_and_skipped_tests_count_as_zero(self):
        self.report("a", events(LOADING, SKIP))
        self.assert_problem(["a"], "0 tests")

    def test_every_report_of_a_package_needs_tests(self):
        self.report("a", events(PASS), "vm-one.json")
        self.report("a", events(), "vm-two.json")
        self.assert_problem(["a"], "vm-two.json")

    def test_empty_file_fails(self):
        self.report("a", "")
        self.assert_problem(["a"], "done")

    def test_failure_fails_even_when_done_says_success(self):
        self.report("a", events(PASS, ("failure", False, False)))
        self.assert_problem(["a"], "failure")

    def test_hidden_error_fails(self):
        self.report("a", events(PASS, ("error", True, False)))
        self.assert_problem(["a"], "error")

    def test_unsuccessful_run_fails(self):
        self.report("a", events(PASS, success=False))
        self.assert_problem(["a"], "success")

    def test_missing_done_event_fails(self):
        self.report("a", events(PASS, done=False))
        self.assert_problem(["a"], "done")

    def test_unfinished_test_fails(self):
        start = json.dumps({"type": "testStart", "test": {"id": 9, "name": "hangs"}})
        self.report("a", start + "\n" + events(PASS))
        self.assert_problem(["a"], "never finished")

    def test_report_that_cannot_be_read_fails(self):
        target = self.root / "packages/a/build/test-reports/vm.json"
        target.parent.mkdir(parents=True)
        target.write_bytes(b"\xff\xfe\x00")
        self.assert_problem(["a"], "cannot be read")

    def test_report_with_another_suffix_fails(self):
        self.report("a", events(PASS), "vm.log")
        self.assert_problem(["a"], "not a .json or .xml report",
                            "packages/{package}/build/test-reports/vm.log")

    def test_truncated_line_fails(self):
        self.report("a", events(PASS) + '{"type": "testSt')
        self.assert_problem(["a"], "not JSON")


class JUnit(Base):
    def test_passing_report_is_accepted(self):
        self.write("results/r.xml", junit('<testcase name="x"/>', tests=1))
        self.assertEqual(self.problems(["a"], XML_PATTERN), [])

    def test_missing_report_fails(self):
        self.assert_problem(["a"], "no report", XML_PATTERN)

    def test_zero_tests_fails(self):
        self.write("results/r.xml", junit("", tests=0))
        self.assert_problem(["a"], "0 tests", XML_PATTERN)

    def test_only_skipped_counts_as_zero(self):
        self.write("results/r.xml", junit('<testcase name="x"><skipped/></testcase>'))
        self.assert_problem(["a"], "0 tests", XML_PATTERN)

    def test_failure_element_fails(self):
        self.write("results/r.xml",
                   junit('<testcase name="x"><failure message="m"/></testcase>'))
        self.assert_problem(["a"], "failure", XML_PATTERN)

    def test_error_count_without_element_fails(self):
        self.write("results/r.xml", junit('<testcase name="x"/>', errors=1))
        self.assert_problem(["a"], "error", XML_PATTERN)

    def test_nested_testsuites(self):
        self.write("results/r.xml",
                   '<testsuites><testsuite><testcase name="x"/></testsuite></testsuites>')
        self.assertEqual(self.problems(["a"], XML_PATTERN), [])

    def test_malformed_xml_fails(self):
        self.write("results/r.xml", "<testsuite>")
        self.assert_problem(["a"], "not XML", XML_PATTERN)


class Unexpected(Base):
    def test_report_from_an_unexpected_package_fails(self):
        self.report("a", events(PASS))
        self.report("b", events(PASS))
        self.assert_problem(["a"], "b: has a report but is not an expected package")

    def test_report_from_a_nested_unexpected_package_fails(self):
        self.report("a", events(PASS))
        self.report("a/example", events(PASS))
        self.assert_problem(["a"], "a/example: has a report but")

    def test_nested_expected_package_is_accepted(self):
        self.report("a/example", events(PASS))
        self.assertEqual(self.problems(["a/example"]), [])

    def test_another_patterns_report_is_not_unexpected(self):
        self.report("a", events(PASS))
        self.report("b", events(PASS), "unit.json")
        self.assertEqual(self.problems(["a"]), [])


class MelosPackages(Base):
    def workspace(self, filters):
        self.write("pubspec.yaml", textwrap.dedent("""\
            name: root
            melos:
              scripts:
                s:
                  exec: dart test
                  packageFilters:
            """) + textwrap.indent(filters, " " * 8))

    def melos(self, *names, returncode=0):
        """A stand-in for `melos list --json` that records its arguments."""
        self.calls = []

        def run(arguments, cwd):
            self.calls.append(arguments)
            listed = [{"name": n, "location": str(self.root / "packages" / n)}
                      for n in names]
            return returncode, json.dumps(listed)

        return run

    def test_filters_become_melos_list_flags(self):
        self.workspace('flutter: false\ndirExists: test\nignore:\n'
                       '  - x\n  - "*y*"\nscope: z*\n')
        found = checker.melos_packages(self.root, "s", self.melos("b", "a/example"))
        self.assertEqual(found, ["a/example", "b"])
        self.assertEqual(self.calls, [[
            "list", "--json", "--no-flutter", "--dir-exists=test",
            "--ignore=x", "--ignore=*y*", "--scope=z*"]])

    def test_flutter_true(self):
        self.workspace("flutter: true\n")
        checker.melos_packages(self.root, "s", self.melos("a"))
        self.assertEqual(self.calls, [["list", "--json", "--flutter"]])

    def test_failing_melos_is_an_error(self):
        self.workspace("flutter: true\n")
        with self.assertRaises(ValueError):
            checker.melos_packages(self.root, "s", self.melos("a", returncode=1))

    def test_unknown_filter_is_an_error(self):
        self.workspace("noPrivate: true\n")
        with self.assertRaises(ValueError):
            checker.melos_packages(self.root, "s", self.melos())

    def test_unknown_script_is_an_error(self):
        self.workspace("flutter: false\n")
        with self.assertRaises(ValueError):
            checker.melos_packages(self.root, "nope", self.melos())

    # Always runs in CI, so a runner without melos fails instead of skipping.
    @unittest.skipUnless(shutil.which("melos") or os.environ.get("CI"),
                         "melos is not on PATH")
    def test_repository_scripts_resolve(self):
        web = checker.melos_packages(REPO, "test:web:single")
        self.assertIn("oidc_core", web)
        self.assertNotIn("jose_plus", web)
        flutter = checker.melos_packages(REPO, "test:flutter:ci")
        self.assertIn("oidc", flutter)
        self.assertNotIn("oidc/example", flutter)
        self.assertEqual(
            checker.melos_packages(REPO, "test:oidc_web:chrome:ci"), ["oidc_web"])


def run_file_by_file(workflow):
    """The packages whose browser steps run every test/*_test.dart on its own."""
    packages = set()
    for job in yaml.safe_load(workflow)["jobs"].values():
        default = job.get("defaults", {}).get("run", {}).get("working-directory")
        for step in job.get("steps", []):
            if re.search(r"(?<![\w/])test/\*_test\.dart", str(step.get("run"))):
                packages.add(step.get("working-directory", default))
    return packages


def without_browser_tests(root, packages):
    """A problem for each file directly in test/ with another @TestOn than 'browser'."""
    problems = []
    for package in sorted(packages):
        files = sorted((pathlib.Path(root) / package / "test").glob("*_test.dart"))
        if not files:
            problems.append(f"{package}/test: no *_test.dart file")
        for file in files:
            found = re.search(r"^@(?:\w+\.)?TestOn\(\s*(['\"])(.*?)\1",
                              file.read_text(encoding="utf-8"), re.MULTILINE)
            if found and found[2].strip() != "browser":
                problems.append(
                    f"{package}/test/{file.name} is @TestOn('{found[2]}'). The browser "
                    "jobs run every file in this folder on its own, and dart test exits "
                    "with 79 when a file has no test to run. Only @TestOn('browser') or "
                    "none at all is allowed here. A file for the VM belongs in "
                    f"{package}/test/vm/, where the VM jobs still find it.")
    return problems


class RunFileByFile(Base):
    """Most of these browser jobs run only in the merge queue. This runs before it."""

    def test_every_file_has_tests_for_a_browser(self):
        packages = run_file_by_file(
            (REPO / ".github/workflows/tests.yaml").read_text(encoding="utf-8"))
        self.assertEqual(packages, {"packages/jose_plus", "packages/oidc_web_core"})
        problems = without_browser_tests(REPO, packages)
        if problems:
            self.fail("\n".join(problems))

    def test_vm_only_file_is_a_problem_only_directly_in_test(self):
        self.write("a/test/everywhere_test.dart", "// @TestOn('vm')\nvoid main() {}\n")
        self.write("a/test/browser_test.dart", "@TestOn('browser')\nlibrary;\n")
        self.write("a/test/vm/server_test.dart", "@TestOn('vm')\nlibrary;\n")
        self.assertEqual(without_browser_tests(self.root, ["a"]), [])
        annotations = {"vm": "@TestOn('vm')", "not_js": '@t.TestOn(\n  "!js")'}
        for name, annotation in annotations.items():
            with self.subTest(annotation):
                self.write(f"a/test/{name}_test.dart", f"// Header.\n{annotation}\nlibrary;\n")
                problems = without_browser_tests(self.root, ["a"])
                self.assertEqual(len(problems), 1, problems)
                self.assertIn(f"a/test/{name}_test.dart is @TestOn", problems[0])
                self.assertIn("belongs in a/test/vm/", problems[0])
                (self.root / f"a/test/{name}_test.dart").unlink()

    def test_package_without_test_files_is_a_problem(self):
        self.assertEqual(without_browser_tests(self.root, ["a"]),
                         ["a/test: no *_test.dart file"])


class Main(Base):
    def test_exit_status(self):
        self.report("a", events(PASS))
        base = ["--root", str(self.root), "--reports", PATTERN, "--package"]
        self.assertEqual(checker.main(base + ["a"]), 0)
        self.assertEqual(checker.main(base + ["a", "b"]), 1)

    def test_melos_script_that_selects_nothing_fails_beside_a_package(self):
        self.report("a", events(PASS))
        argv = ["--root", str(self.root), "--reports", PATTERN,
                "--package", "a", "--melos-script", "s"]
        with mock.patch.object(checker, "melos_packages", return_value=[]):
            self.assertEqual(checker.main(argv), 1)


if __name__ == "__main__":
    unittest.main()
