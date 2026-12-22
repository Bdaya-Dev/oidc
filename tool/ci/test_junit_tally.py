"""Self-test for tool/ci/junit_tally.py.

Run from the repository root: python3 -m unittest tool/ci/test_junit_tally.py
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(__file__))

import junit_tally  # noqa: E402

SCRIPT = os.path.join(os.path.dirname(__file__), "junit_tally.py")


def suite(cases: str, **attrs: str) -> str:
    """A report shaped like the ones AGP writes for connectedAndroidTest."""
    attr_text = " ".join(f'{k}="{v}"' for k, v in attrs.items())
    return (
        "<?xml version='1.0' encoding='UTF-8' ?>\n"
        f'<testsuite name="com.bdayadev.oidc.example.MainActivityTest" {attr_text} '
        'time="120.0" hostname="localhost">\n'
        '  <properties><property name="device" value="emulator-5554 - 13" /></properties>\n'
        f"{cases}"
        "</testsuite>\n"
    )


def case(name: str, body: str = "") -> str:
    tail = f">{body}</testcase>" if body else " />"
    return (
        f'  <testcase name="runDartTest[{name}]" '
        f'classname="com.bdayadev.oidc.example.MainActivityTest" time="1.5"{tail}\n'
    )


FOUR_PASSED = suite(
    case("app_test OIDC conformance basic")
    + case("offline_mode_test a")
    + case("offline_mode_test b")
    + case("offline_mode_test c"),
    tests="4",
    failures="0",
    errors="0",
    skipped="0",
)


class TallyTest(unittest.TestCase):
    def setUp(self) -> None:
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)

    def write(self, rel: str, content: str) -> str:
        path = os.path.join(self.dir.name, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            f.write(content)
        return path

    def test_passing_run(self) -> None:
        self.write("connected/debug/TEST-emu.xml", FOUR_PASSED)
        t = junit_tally.tally([self.dir.name], min_tests=4)
        self.assertEqual(t.errors, [])
        self.assertEqual(t.count("passed"), 4)
        self.assertEqual(t.cases[0].name, "runDartTest[app_test OIDC conformance basic]")

    def test_below_floor(self) -> None:
        self.write("a.xml", FOUR_PASSED)
        t = junit_tally.tally([self.dir.name], min_tests=5)
        self.assertEqual(len(t.errors), 1)
        self.assertIn("4 test(s) ran, expected at least 5", t.errors[0])

    def test_skipped_cases_do_not_count_toward_the_floor(self) -> None:
        self.write(
            "a.xml",
            suite(case("x", "<skipped />") + case("y"), tests="2", skipped="1"),
        )
        t = junit_tally.tally([self.dir.name], min_tests=2)
        self.assertIn("1 test(s) ran, expected at least 2", t.errors[0])

    def test_failure_is_named(self) -> None:
        self.write(
            "a.xml",
            suite(
                case("ok")
                + case(
                    "app_test hybrid",
                    "<failure>java.lang.AssertionError: Dart test failed: app_test hybrid\n"
                    "\tat pl.leancode...</failure>",
                ),
                tests="2",
                failures="1",
            ),
        )
        t = junit_tally.tally([self.dir.name], min_tests=1)
        self.assertEqual(
            t.errors,
            [
                "failed: com.bdayadev.oidc.example.MainActivityTest."
                "runDartTest[app_test hybrid]: java.lang.AssertionError: "
                "Dart test failed: app_test hybrid"
            ],
        )

    def test_error_element_fails(self) -> None:
        self.write("a.xml", suite(case("boom", '<error message="crashed" />'), tests="1", errors="1"))
        t = junit_tally.tally([self.dir.name], min_tests=1)
        self.assertEqual(t.count("error"), 1)
        self.assertIn("error: ", t.errors[0])
        self.assertIn("crashed", t.errors[0])

    def test_no_report_in_directory(self) -> None:
        os.makedirs(os.path.join(self.dir.name, "connected"))
        t = junit_tally.tally([self.dir.name], min_tests=1)
        self.assertIn("no JUnit XML report in this directory", t.errors[0])

    def test_missing_path(self) -> None:
        t = junit_tally.tally([os.path.join(self.dir.name, "nope")], min_tests=1)
        self.assertIn("does not exist", t.errors[0])

    def test_no_paths(self) -> None:
        t = junit_tally.tally([], min_tests=1)
        self.assertIn("no report path was given", t.errors)

    def test_truncated_report(self) -> None:
        self.write("a.xml", FOUR_PASSED[: len(FOUR_PASSED) // 2])
        t = junit_tally.tally([self.dir.name], min_tests=1)
        self.assertIn("not a readable XML report", t.errors[0])

    def test_wrong_root_element(self) -> None:
        self.write("a.xml", "<html><body>report</body></html>")
        t = junit_tally.tally([self.dir.name], min_tests=1)
        self.assertIn("root element is <html>", t.errors[0])

    def test_declared_counts_must_match_cases(self) -> None:
        # A suite that says it ran 13 tests but contains 11 lost two.
        self.write("a.xml", suite(case("a") + case("b"), tests="3", failures="0"))
        t = junit_tally.tally([self.dir.name], min_tests=1)
        self.assertIn("declares tests=3 but contains 2", t.errors[0])

    def test_non_numeric_declared_count_fails(self) -> None:
        self.write("a.xml", suite(case("a"), tests="many"))
        t = junit_tally.tally([self.dir.name], min_tests=1)
        self.assertIn("declares tests=many", t.errors[0])

    def test_testsuites_root_and_several_files(self) -> None:
        self.write(
            "d1/TEST-a.xml",
            "<testsuites>" + suite(case("a"), tests="1").split("?>\n", 1)[1] + "</testsuites>",
        )
        self.write("d2/TEST-b.xml", suite(case("b") + case("c"), tests="2"))
        t = junit_tally.tally([self.dir.name], min_tests=3)
        self.assertEqual(t.errors, [])
        self.assertEqual(len(t.files), 2)

    def test_json_report(self) -> None:
        self.write("a.xml", FOUR_PASSED)
        data = junit_tally.tally([self.dir.name], min_tests=4).to_json()
        self.assertEqual(data["schema"], "oidc.junit_tally/1")
        self.assertTrue(data["ok"])
        self.assertEqual(data["totals"]["passed"], 4)


class CommandLineTest(unittest.TestCase):
    def setUp(self) -> None:
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.summary = os.path.join(self.dir.name, "summary.md")

    def run_tool(self, *args: str) -> subprocess.CompletedProcess:
        env = dict(os.environ, GITHUB_STEP_SUMMARY=self.summary)
        return subprocess.run(
            [sys.executable, SCRIPT, *args],
            capture_output=True,
            text=True,
            env=env,
            check=False,
        )

    def test_pass(self) -> None:
        report = os.path.join(self.dir.name, "r")
        os.makedirs(report)
        with open(os.path.join(report, "a.xml"), "w", encoding="utf-8") as f:
            f.write(FOUR_PASSED)
        out = os.path.join(self.dir.name, "tally.json")
        r = self.run_tool("--min-tests", "4", "--json", out, report)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        with open(out, encoding="utf-8") as f:
            self.assertTrue(json.load(f)["ok"])
        with open(self.summary, encoding="utf-8") as f:
            self.assertIn("4 passed", f.read())

    def test_fail(self) -> None:
        r = self.run_tool(os.path.join(self.dir.name, "missing"))
        self.assertEqual(r.returncode, 1)
        self.assertIn("::error::", r.stdout)

    def test_bad_arguments(self) -> None:
        r = self.run_tool("--min-tests", "lots", "x")
        self.assertEqual(r.returncode, 64)


if __name__ == "__main__":
    unittest.main()
