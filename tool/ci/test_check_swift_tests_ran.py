"""Self-test for check_swift_tests_ran.py.

Run: python3 -m unittest tool/ci/test_check_swift_tests_ran.py
"""

import contextlib
import io
import os
import subprocess
import sys
import tempfile
import textwrap
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "check_swift_tests_ran.py")
REPO = os.path.dirname(os.path.dirname(HERE))
COORDINATOR_TESTS = os.path.join(
    REPO, "packages", "oidc_darwin", "darwin", "coordinator_tests", "Tests"
)

sys.path.insert(0, HERE)
import check_swift_tests_ran as checker  # noqa: E402


def xunit(*names, skipped=(), failed=()):
    cases = []
    for n in names:
        body = ""
        if n in skipped:
            body = "<skipped/>"
        elif n in failed:
            body = '<failure message="failure"></failure>'
        cases.append(
            f'<testcase classname="M.C" name="{n}" time="0.01">{body}</testcase>'
        )
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n<testsuites>\n'
        f'<testsuite name="TestResults" errors="0" tests="{len(names)}" failures="0" time="0.1">\n'
        + "\n".join(cases)
        + "\n</testsuite>\n</testsuites>\n"
    )


# The shape that hid three coordinator tests: methods declared inside a
# helper struct after the XCTestCase class closes.
STRUCT_HIDDEN = textwrap.dedent(
    """\
    import XCTest

    final class FooTests: XCTestCase {
      func testA() {}
      func testB() async throws {}
    }

    struct LCG {
      mutating func next() -> UInt64 { 0 }
      func testHidden() {}
    }
    """
)


class CheckSwiftTestsRanTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.src = os.path.join(self.dir.name, "Tests")
        os.makedirs(os.path.join(self.src, "Sub"))

    def write_swift(self, rel, text):
        with open(os.path.join(self.src, rel), "w", encoding="utf-8") as f:
            f.write(text)

    def write_xunit(self, text):
        p = os.path.join(self.dir.name, "results.xml")
        with open(p, "w", encoding="utf-8") as f:
            f.write(text)
        return p

    def run_script(self, xml_path, *dirs):
        return subprocess.run(
            [sys.executable, SCRIPT, xml_path, *(dirs or (self.src,))],
            capture_output=True,
            text=True,
        )

    def test_all_declared_tests_ran_exit_0(self):
        self.write_swift("A.swift", "class T: XCTestCase {\n  func testA() {}\n  func testB() {}\n}\n")
        r = self.run_script(self.write_xunit(xunit("testA", "testB")))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("2 declared, 2 executed, 0 declared but not run", r.stdout)

    def test_test_hidden_in_a_struct_exit_1_and_named(self):
        self.write_swift("A.swift", STRUCT_HIDDEN)
        r = self.run_script(self.write_xunit(xunit("testA", "testB")))
        self.assertEqual(r.returncode, 1)
        self.assertIn("::error::Swift test declared but never run: testHidden", r.stdout)
        self.assertNotIn("testA", r.stdout.split("not run", 1)[1])

    def test_case_marked_skipped_does_not_count_as_run(self):
        # SwiftPM 6.0's xUnit writer never emits <skipped> (an XCTSkip test is
        # a plain <testcase>), so this only matters for other writers.
        self.write_swift("A.swift", "func testA() {}\nfunc testB() {}\n")
        r = self.run_script(self.write_xunit(xunit("testA", "testB", skipped=("testB",))))
        self.assertEqual(r.returncode, 1)
        self.assertIn("never run: testB", r.stdout)

    def test_failed_case_counts_as_run(self):
        # Failures are swift test's own exit status; this check is about discovery.
        self.write_swift("A.swift", "func testA() {}\n")
        r = self.run_script(self.write_xunit(xunit("testA", failed=("testA",))))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_duplicate_names_need_one_run_each(self):
        self.write_swift("A.swift", "class A: XCTestCase { func testSame() {} }\n")
        self.write_swift("Sub/B.swift", "class B: XCTestCase { func testSame() {} }\n")
        r = self.run_script(self.write_xunit(xunit("testSame")))
        self.assertEqual(r.returncode, 1)
        self.assertIn("never run: testSame", r.stdout)
        r = self.run_script(self.write_xunit(xunit("testSame", "testSame")))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_swift_testing_style_name_suffix_is_accepted(self):
        self.write_swift("A.swift", "func testA() {}\n")
        r = self.run_script(self.write_xunit(xunit("testA()")))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_methods_with_arguments_are_not_tests(self):
        self.write_swift("A.swift", "func testHelper(_ x: Int) {}\nfunc tested() {}\nfunc testA() {}\n")
        self.assertEqual(
            checker.declared_tests([self.src]), {"tested": 1, "testA": 1}
        )

    def test_comments_and_strings_are_not_declarations(self):
        self.write_swift(
            "A.swift",
            textwrap.dedent(
                '''\
                // func testLineComment() {}
                /* outer /* nested */ func testBlockComment() {} */
                let s = "func testInString() {}"
                let m = """
                  func testInMultiline() {}
                  """
                let raw = #"func testInRaw() {} "quoted" "#
                func testReal() {}
                '''
            ),
        )
        self.assertEqual(checker.declared_tests([self.src]), {"testReal": 1})

    def test_string_interpolation_is_code_not_string_end(self):
        # A quote inside \( ... \) belongs to the interpolated expression, not
        # to the enclosing string. Ending the string there let the "/*" inside
        # open a block comment that swallowed every later declaration.
        self.write_swift(
            "A.swift",
            textwrap.dedent(
                '''\
                let a = "x \\(f("/*")) y"
                let b = "\\(g(")", "(") + h("\\("nested")")) z"
                let c = #"raw \\#(f("/*")) "q" "#
                let d = """
                  \\(f("*/ /*"))
                  """
                func testAfterInterpolation() {}
                '''
            ),
        )
        self.assertEqual(
            checker.declared_tests([self.src]), {"testAfterInterpolation": 1}
        )

    def test_executed_but_not_declared_exit_1_and_named(self):
        # Any parser blind spot that hides a declaration shows up here: a test
        # ran that the sources don't seem to declare.
        self.write_swift("A.swift", "func testA() {}\n")
        r = self.run_script(self.write_xunit(xunit("testA", "testUnseen")))
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("::error::Swift test ran but no declaration was found: testUnseen", r.stdout)

    def test_missing_xunit_exit_2(self):
        self.write_swift("A.swift", "func testA() {}\n")
        r = self.run_script(os.path.join(self.dir.name, "nope.xml"))
        self.assertEqual(r.returncode, 2)
        self.assertIn("FileNotFoundError", r.stderr)

    def test_unparsable_xunit_exit_2(self):
        self.write_swift("A.swift", "func testA() {}\n")
        r = self.run_script(self.write_xunit("<testsuites><testcase"))
        self.assertEqual(r.returncode, 2)
        self.assertIn("ParseError", r.stderr)

    def test_report_without_test_cases_exit_2(self):
        self.write_swift("A.swift", "func testA() {}\n")
        r = self.run_script(self.write_xunit("<testsuites></testsuites>"))
        self.assertEqual(r.returncode, 2)
        self.assertIn("no <testcase> entries", r.stderr)

    def test_non_utf8_source_exit_2(self):
        with open(os.path.join(self.src, "A.swift"), "wb") as f:
            f.write(b"func testA() {}\n// \xff\xfe\n")
        r = self.run_script(self.write_xunit(xunit("testA")))
        self.assertEqual(r.returncode, 2)
        self.assertIn("UnicodeDecodeError", r.stderr)

    def test_no_declared_tests_exit_2(self):
        self.write_swift("A.swift", "struct X {}\n")
        r = self.run_script(self.write_xunit(xunit("testA")))
        self.assertEqual(r.returncode, 2)
        self.assertIn("no `func test...()` declarations", r.stderr)

    def test_missing_source_dir_exit_2(self):
        r = self.run_script(self.write_xunit(xunit("testA")), os.path.join(self.dir.name, "nope"))
        self.assertEqual(r.returncode, 2)
        self.assertIn("not a directory", r.stderr)

    def test_unreadable_subdirectory_exit_2(self):
        # os.walk skips a directory it cannot list unless told otherwise, so
        # a test declared in an unreadable subtree would go unchecked.
        self.write_swift("A.swift", "final class T: XCTestCase { func testA() {} }\n")
        self.write_swift(os.path.join("Sub", "B.swift"), "struct H { func testHidden() {} }\n")
        xml = self.write_xunit(xunit("testA"))
        sub = os.path.join(self.src, "Sub")
        real_scandir = os.scandir

        def scandir(path="."):
            if os.path.normpath(os.fspath(path)) == os.path.normpath(sub):
                raise PermissionError(13, "Permission denied", os.fspath(path))
            return real_scandir(path)

        err = io.StringIO()
        with mock.patch.object(os, "scandir", scandir), contextlib.redirect_stderr(err), \
                contextlib.redirect_stdout(io.StringIO()):
            rc = checker.main([xml, self.src])
        self.assertEqual(rc, 2)
        self.assertIn("PermissionError", err.getvalue())

    def test_usage_exit_2(self):
        r = subprocess.run([sys.executable, SCRIPT], capture_output=True, text=True)
        self.assertEqual(r.returncode, 2)
        self.assertIn("usage:", r.stderr)

    def test_coordinator_sources_declare_tests(self):
        # The CI step points at this directory; an empty match would make the
        # gate meaningless, so pin that the real sources are found and parsed.
        declared = checker.declared_tests([COORDINATOR_TESTS])
        self.assertIn("testS1FastPathStartsSynchronously", declared)
        self.assertIn("testTimeoutRepliesTimedOutNotCancelled", declared)


if __name__ == "__main__":
    unittest.main()
