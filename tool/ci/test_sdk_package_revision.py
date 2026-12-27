"""Self-test for sdk_package_revision.py.

Run: python3 -m unittest tool/ci/test_sdk_package_revision.py
"""

import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import sdk_package_revision as spr  # noqa: E402

SCRIPT = os.path.join(HERE, "sdk_package_revision.py")

# The shape sdkmanager writes for the Android Emulator 37.3.10.
EMULATOR = """Pkg.UserSrc=false
Pkg.Revision=37.3.10
Pkg.Path=emulator
Pkg.Desc=Android Emulator
"""


def run(*args):
    return subprocess.run([sys.executable, SCRIPT, *args], capture_output=True, text=True)


class ParseTest(unittest.TestCase):
    def test_reads_the_revision(self):
        self.assertEqual(spr.revision(EMULATOR), "37.3.10")

    def test_spaces_colons_and_comments(self):
        text = "# header\n! also a comment\nPkg.Revision : 28.2.13676358\r\n"
        self.assertEqual(spr.revision(text), "28.2.13676358")

    def test_missing_or_bad_revision_is_none(self):
        self.assertIsNone(spr.revision("Pkg.Path=emulator\n"))
        self.assertIsNone(spr.revision("Pkg.Revision=\n"))
        self.assertIsNone(spr.revision("Pkg.Revision=37.3.10 rc1\n"))
        self.assertIsNone(spr.revision(""))

    def test_matching(self):
        self.assertTrue(spr.matches("37.3.10", "37.3.10"))
        self.assertTrue(spr.matches("37.3.10.0", "37.3.10"))
        self.assertFalse(spr.matches("37.3.100", "37.3.10"))
        self.assertFalse(spr.matches("37.4.1", "37.3.10"))


class CommandTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)

    def props(self, text):
        p = os.path.join(self.dir.name, "source.properties")
        with open(p, "w", encoding="utf-8") as f:
            f.write(text)
        return p

    def test_expected_revision_exits_0_and_prints_it(self):
        r = run(self.props(EMULATOR), "--expect", "37.3.10")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(r.stdout.strip(), "37.3.10")

    def test_other_revision_exits_3(self):
        r = run(self.props(EMULATOR), "--expect", "36.3.10")
        self.assertEqual(r.returncode, 3)
        self.assertEqual(r.stdout.strip(), "37.3.10")

    def test_missing_file_fails_closed(self):
        r = run(os.path.join(self.dir.name, "nope.properties"), "--expect", "37.3.10")
        self.assertEqual(r.returncode, 1)

    def test_unparseable_file_fails_closed(self):
        r = run(self.props("garbage without a revision\n"), "--expect", "37.3.10")
        self.assertEqual(r.returncode, 1)

    def test_bad_arguments(self):
        self.assertEqual(run().returncode, 64)
        self.assertEqual(run(self.props(EMULATOR), "--expect").returncode, 64)
        self.assertEqual(run(self.props(EMULATOR), "--expect", "latest").returncode, 64)


if __name__ == "__main__":
    unittest.main()
