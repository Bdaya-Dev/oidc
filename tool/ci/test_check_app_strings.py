"""Tests for check_app_strings.py.

Run: python3 -m unittest tool/ci/test_check_app_strings.py
"""

import contextlib
import io
import os
import pathlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HERE = pathlib.Path(__file__).resolve().parent
SCRIPT = HERE / "check_app_strings.py"
sys.path.insert(0, str(HERE))
import check_app_strings as checker  # noqa: E402
CHANNEL = "dev.bdaya.oidc_darwin/test_hooks"


def run(*args):
    return subprocess.run([sys.executable, str(SCRIPT), *args],
                          capture_output=True, text=True)


class CheckAppStrings(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.app = pathlib.Path(self.tmp.name) / "Runner.app"
        (self.app / "Frameworks" / "App.framework").mkdir(parents=True)
        self.binary = self.app / "Runner"
        self.binary.write_bytes(b"\x00\xcf\xfa\xedsome code\x00")
        (self.app / "Info.plist").write_text("<plist/>")

    def tearDown(self):
        self.tmp.cleanup()

    def test_absent_passes_when_no_file_has_it(self):
        r = run("--absent", CHANNEL, str(self.app))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("2 files", r.stdout)

    def test_absent_fails_naming_the_file_that_has_it(self):
        nested = self.app / "Frameworks" / "App.framework" / "App"
        nested.write_bytes(b"\x00" + CHANNEL.encode() + b"\x00")
        r = run("--absent", CHANNEL, str(self.app))
        self.assertEqual(r.returncode, 1)
        self.assertIn("App.framework/App", r.stdout)

    def test_present_passes_when_a_file_has_it(self):
        self.binary.write_bytes(b"x" * 70000 + CHANNEL.encode() + b"y")
        r = run("--present", CHANNEL, str(self.app))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_present_finds_a_string_across_read_chunks(self):
        # The scan reads in chunks; a match split between two must count.
        data = bytearray(b"z" * (1 << 20))
        cut = (1 << 16) - 5
        data[cut:cut + len(CHANNEL)] = CHANNEL.encode()
        self.binary.write_bytes(bytes(data))
        r = run("--present", CHANNEL, str(self.app))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_present_fails_when_no_file_has_it(self):
        r = run("--present", CHANNEL, str(self.app))
        self.assertEqual(r.returncode, 1)

    def test_symlinks_are_not_followed_twice_or_out_of_the_bundle(self):
        outside = pathlib.Path(self.tmp.name) / "outside"
        outside.write_bytes(CHANNEL.encode())
        try:
            os.symlink(outside, self.app / "link")
        except (OSError, NotImplementedError):
            self.skipTest("symlinks unavailable")
        r = run("--absent", CHANNEL, str(self.app))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_a_missing_bundle_is_an_error(self):
        r = run("--absent", CHANNEL, str(self.app / "nope"))
        self.assertEqual(r.returncode, 2)

    def test_an_empty_bundle_is_an_error(self):
        empty = pathlib.Path(self.tmp.name) / "Empty.app"
        empty.mkdir()
        r = run("--absent", CHANNEL, str(empty))
        self.assertEqual(r.returncode, 2)

    def test_an_empty_string_is_a_usage_error(self):
        r = run("--absent", "", str(self.app))
        self.assertEqual(r.returncode, 2)

    def test_an_unreadable_directory_is_an_error(self):
        # os.walk skips a directory it cannot list unless told otherwise, so
        # --absent would pass without reading the files below it.
        hidden = self.app / "Frameworks" / "App.framework"
        (hidden / "App").write_bytes(CHANNEL.encode())
        real_scandir = os.scandir

        def scandir(path="."):
            if os.path.normpath(os.fspath(path)) == os.path.normpath(str(hidden)):
                raise PermissionError(13, "Permission denied", os.fspath(path))
            return real_scandir(path)

        out = io.StringIO()
        with mock.patch.object(os, "scandir", scandir), contextlib.redirect_stdout(out):
            rc = checker.main(["check_app_strings.py", "--absent", CHANNEL, str(self.app)])
        self.assertEqual(rc, 2)
        self.assertIn("Permission denied", out.getvalue())

    def test_bad_usage_is_an_error(self):
        self.assertEqual(run(str(self.app)).returncode, 2)
        self.assertEqual(run("--both", CHANNEL, str(self.app)).returncode, 2)


if __name__ == "__main__":
    unittest.main()
