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
        t = junit_tally.tally(
            [self.dir.name], min_tests=2, allowed_skips={"x": "cannot run here"}
        )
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

    def test_floor_met_without_app_test_fails_the_file_floor(self) -> None:
        # desktop_shared_port_test's placeholder passes on every shard, so it
        # and the 3 offline tests reach a floor of 4 with no app_test case.
        self.write(
            "a.xml",
            suite(
                case("desktop_shared_port_test placeholder")
                + case("offline_mode_test a")
                + case("offline_mode_test b")
                + case("offline_mode_test c"),
                tests="4",
            ),
        )
        self.assertEqual(junit_tally.tally([self.dir.name], min_tests=4).errors, [])
        t = junit_tally.tally(
            [self.dir.name],
            min_tests=4,
            min_per_file={"app_test": 1, "offline_mode_test": 3},
        )
        self.assertEqual(
            t.errors, ["0 test(s) from app_test ran, expected at least 1"]
        )

    def test_file_floor_passes_and_ignores_skipped_cases(self) -> None:
        self.write(
            "a.xml",
            suite(
                case("app_test OIDC conformance basic")
                + case("app_test OIDC conformance config", "<skipped />")
                + case("offline_mode_test a")
                + case("offline_mode_test b")
                + case("offline_mode_test c"),
                tests="5",
                skipped="1",
            ),
        )
        allowed = {"app_test OIDC conformance config": "cannot run here"}
        self.assertEqual(
            junit_tally.tally(
                [self.dir.name],
                min_tests=4,
                min_per_file={"app_test": 1, "offline_mode_test": 3},
                allowed_skips=allowed,
            ).errors,
            [],
        )
        self.assertEqual(
            junit_tally.tally(
                [self.dir.name],
                min_tests=1,
                min_per_file={"app_test": 2},
                allowed_skips=allowed,
            ).errors,
            ["1 test(s) from app_test ran, expected at least 2"],
        )

    def test_dart_test_file(self) -> None:
        self.assertEqual(
            junit_tally.dart_test_file("runDartTest[app_test OIDC Conformance Test]"),
            "app_test",
        )
        self.assertIsNone(junit_tally.dart_test_file("someOtherTest"))
        self.assertIsNone(junit_tally.dart_test_file("runDartTest[app_test]"))

    def test_nested_suite_cases_count_once(self) -> None:
        inner = (
            '  <testsuite name="inner" tests="2">\n'
            + case("b")
            + case("c")
            + "  </testsuite>\n"
        )
        self.write("a.xml", suite(case("a") + inner, tests="3"))
        t = junit_tally.tally([self.dir.name], min_tests=1)
        self.assertEqual(t.errors, [])
        self.assertEqual([c.name for c in t.cases], [
            "runDartTest[a]", "runDartTest[b]", "runDartTest[c]",
        ])

    def test_testsuites_root_over_nested_suites_counts_once(self) -> None:
        inner = '<testsuite name="inner" tests="1">' + case("b") + "</testsuite>"
        body = suite(case("a") + inner, tests="2").split("?>\n", 1)[1]
        self.write("a.xml", "<testsuites>" + body + "</testsuites>")
        t = junit_tally.tally([self.dir.name], min_tests=1)
        self.assertEqual(t.errors, [])
        self.assertEqual(len(t.cases), 2)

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

    def test_bad_min_file(self) -> None:
        for spec in ("app_test", "app_test=", "=1", "app_test=one"):
            r = self.run_tool("--min-file", spec, "x")
            self.assertEqual(r.returncode, 64, spec)



SKIPPED = "app_test OIDC Conformance: Dynamic RP"


class ExpectationsTest(unittest.TestCase):
    """A test that skips itself is a <skipped> case with patrol_plus 6.1.0."""

    def setUp(self) -> None:
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.report = os.path.join(self.dir.name, "report.xml")
        with open(self.report, "w", encoding="utf-8") as f:
            f.write(
                suite(
                    case("app_test OIDC Conformance: Config RP")
                    + case(SKIPPED, "<skipped />"),
                    tests="2",
                    skipped="1",
                )
            )

    def run_script(self, tests: int, allowed: dict, leg: str = "android-rest"):
        path = os.path.join(self.dir.name, "expected.json")
        with open(path, "w", encoding="utf-8") as f:
            json.dump(
                {
                    "schema": "oidc.patrol_expected_tests/1",
                    "legs": {
                        "android-rest": {"tests": tests, "allowed_skips": allowed}
                    },
                },
                f,
            )
        return subprocess.run(
            [sys.executable, SCRIPT, "--expectations", path, "--leg", leg, self.report],
            capture_output=True,
            text=True,
            env={k: v for k, v in os.environ.items() if k != "GITHUB_STEP_SUMMARY"},
        )

    def test_a_skip_fails_without_an_allowlist(self) -> None:
        result = junit_tally.tally([self.report], 1)
        self.assertEqual(
            result.errors, [f"skipped, which is not allowed: {SKIPPED}"]
        )

    def test_passes_an_allowed_skip_and_the_exact_count(self) -> None:
        run = self.run_script(2, {SKIPPED: "no hosted request object"})
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)

    def test_fails_a_skip_the_leg_does_not_allow(self) -> None:
        run = self.run_script(2, {"app_test another": "reason"})
        self.assertEqual(run.returncode, 1, run.stdout + run.stderr)
        self.assertIn(f"not allowed: {SKIPPED}", run.stdout)

    def test_fails_a_repeated_test_name(self) -> None:
        # Two of one test make up the count while another never ran.
        path = os.path.join(self.dir.name, "repeat.xml")
        with open(path, "w", encoding="utf-8") as f:
            f.write(suite(case("app_test a") + case("app_test a"), tests="2"))
        result = junit_tally.tally([path], 1, expected_tests=2)
        self.assertEqual(len(result.errors), 1, result.errors)
        self.assertIn("app_test a is reported more than once", result.errors[0])

    def test_fails_another_count(self) -> None:
        run = self.run_script(3, {SKIPPED: "reason"})
        self.assertEqual(run.returncode, 1, run.stdout + run.stderr)
        self.assertIn("expects exactly 3", run.stdout)

    def test_warns_about_an_allowed_skip_that_ran(self) -> None:
        run = self.run_script(
            2,
            {SKIPPED: "reason", "app_test OIDC Conformance: Config RP": "reason"},
        )
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        self.assertIn("::warning::app_test OIDC Conformance: Config RP", run.stdout)

    def test_an_unknown_leg_is_a_usage_error(self) -> None:
        run = self.run_script(2, {}, leg="android-none")
        self.assertEqual(run.returncode, 64, run.stdout + run.stderr)


if __name__ == "__main__":
    unittest.main()
