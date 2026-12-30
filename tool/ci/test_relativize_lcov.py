"""Tests for tool/ci/relativize_lcov.py, which every job that produces a
coverage file runs on its own runner before uploading it."""

import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "relativize_lcov.py")
BASE = "packages/oidc/example"
WIN = "D:\\a\\oidc\\oidc"
MAC = "/Users/runner/work/oidc/oidc"
LINUX = "/home/runner/work/oidc/oidc"


def record(path):
    return f"SF:{path}\nDA:1,1\nLF:1\nLH:1\nend_of_record\n"


class RelativizeLcovTest(unittest.TestCase):
    def run_(self, texts, workspace, *flags):
        with tempfile.TemporaryDirectory() as d:
            paths = []
            for i, text in enumerate(texts):
                paths.append(os.path.join(d, f"{i}-coverage.info"))
                if text is not None:
                    with open(paths[-1], "w", encoding="utf-8", newline="") as f:
                        f.write(text)
            r = subprocess.run([sys.executable, SCRIPT, "--workspace", workspace, "--base", BASE, *flags, *paths],
                               capture_output=True, text=True)
            out = []
            for p in paths:
                if os.path.exists(p):
                    with open(p, encoding="utf-8", newline="") as f:
                        out.append(f.read())
            return r, out

    def assertRewritten(self, path, workspace, expected, *flags):
        r, out = self.run_([record(path)], workspace, *flags)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(out, [record(expected)])

    def assertRefused(self, path, workspace, *flags):
        good = record("lib/main.dart")
        r, out = self.run_([good, record(path)], workspace, *flags)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("1-coverage.info", r.stdout)
        self.assertIn(path, r.stdout)
        # All or nothing: no file is rewritten when one of them is refused.
        self.assertEqual(out, [good, record(path)])

    def test_windows_backslashes(self):
        self.assertRewritten(WIN + "\\packages\\oidc_android\\lib\\oidc_android.dart", WIN,
                             "packages/oidc_android/lib/oidc_android.dart")

    def test_windows_drive_letter_case_mismatch(self):
        self.assertRewritten("d:\\a\\oidc\\oidc\\packages\\oidc\\lib\\oidc.dart", WIN,
                             "packages/oidc/lib/oidc.dart")

    def test_macos_and_linux_absolute(self):
        for root in [MAC, LINUX, LINUX + "/"]:
            with self.subTest(root=root):
                self.assertRewritten(root.rstrip("/") + "/packages/oidc/lib/oidc.dart", root,
                                     "packages/oidc/lib/oidc.dart")

    def test_paths_relative_to_the_test_directory(self):
        # What `flutter test --coverage` writes on the macOS legs.
        self.assertRewritten("../../oidc_core/lib/a.dart", MAC, "packages/oidc_core/lib/a.dart")
        self.assertRewritten("lib/main.dart", MAC, BASE + "/lib/main.dart")

    def test_combine_coverage_output_is_rooted_at_the_workspace(self):
        with tempfile.TemporaryDirectory() as ws:
            os.makedirs(os.path.join(ws, "packages", "oidc_cli", "lib"))
            with open(os.path.join(ws, "packages", "oidc_cli", "lib", "a.dart"), "w") as f:
                f.write("")
            self.assertRewritten("/packages/oidc_cli/lib/a.dart", ws, "packages/oidc_cli/lib/a.dart",
                                 "--repo-rooted")
            # A system path is not a repository path.
            self.assertRefused("/usr/lib/a.dart", ws, "--repo-rooted")

    def test_a_path_outside_the_workspace_fails(self):
        for path, root in [("C:\\Users\\x\\Pub\\Cache\\a.dart", WIN),
                           (LINUX + "-other/a.dart", LINUX),
                           (LINUX + "/../a.dart", LINUX),
                           ("../../../../a.dart", LINUX),
                           ("/packages/oidc_cli/lib/a.dart", LINUX),
                           # Only the drive letter ignores case.
                           ("D:\\a\\OIDC\\oidc\\a.dart", WIN)]:
            with self.subTest(path=path):
                self.assertRefused(path, root)

    def test_compiled_javascript_is_not_a_dart_source(self):
        # What Patrol's web report named on run 51739127007: the served
        # JavaScript, not the Dart it was compiled from.
        for path in ["rp.oidc.test22433/packages/clock/src/stopwatch.dart.lib.js",
                     "rp.oidc.test22433/main.dart.js",
                     "www.certification.openid.net/test/x/check_session_iframe"]:
            with self.subTest(path=path):
                self.assertRefused(path, LINUX)

    def test_files_that_never_ran_are_dropped_on_request(self):
        # Patrol's web report lists a file the browser never loaded with 0 on
        # nearly every line, imports included, which no other platform counts.
        hit = "SF:lib/a.dart\nDA:1,0\nDA:2,3\nend_of_record\n"
        unhit = "SF:lib/b.dart\nDA:1,0\nDA:2,0\nLF:2\nLH:0\nend_of_record\n"
        r, out = self.run_([unhit + hit + unhit], LINUX, "--drop-unhit")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(out, [hit.replace("lib/a.dart", BASE + "/lib/a.dart")])

    def test_a_malformed_report_is_refused_not_filtered(self):
        hit = "SF:lib/a.dart\nDA:1,1\nend_of_record\n"
        for bad in ["SF:lib/b.dart\nDA:1,1\n",
                    "SF:lib/b.dart\nDA:1,0\nWHAT:1\nend_of_record\n"]:
            with self.subTest(bad=bad):
                r, out = self.run_([hit + bad], LINUX, "--drop-unhit")
                self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
                self.assertEqual(out, [hit + bad])

    def test_a_missing_file_fails(self):
        r, _ = self.run_([None], LINUX)
        self.assertEqual(r.returncode, 1)


if __name__ == "__main__":
    unittest.main()
