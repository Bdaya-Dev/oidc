"""Self-test for plist_has_keys.py.

Run: python3 -m unittest tool/ci/test_plist_has_keys.py
"""

import os
import plistlib
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "plist_has_keys.py")


def rc(path):
    return subprocess.run([sys.executable, SCRIPT, path], capture_output=True).returncode


class PlistHasKeysTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)

    def write(self, name, data):
        p = os.path.join(self.dir.name, name)
        with open(p, "wb") as f:
            f.write(data)
        return p

    def test_keys_exit_0(self):
        p = self.write("k.plist", plistlib.dumps({"flutter.token": "x"}))
        self.assertEqual(rc(p), 0)

    def test_binary_plist_with_keys_exit_0(self):
        p = self.write("b.plist", plistlib.dumps({"a": 1}, fmt=plistlib.FMT_BINARY))
        self.assertEqual(rc(p), 0)

    def test_empty_plist_exit_1(self):
        # What cfprefsd leaves behind after `defaults delete`.
        p = self.write("e.plist", plistlib.dumps({}))
        self.assertEqual(rc(p), 1)

    def test_missing_file_exit_1(self):
        self.assertEqual(rc(os.path.join(self.dir.name, "absent.plist")), 1)

    def test_unparsable_file_exit_2_never_empty(self):
        p = self.write("bad.plist", b"\x00not a plist\xff")
        self.assertEqual(rc(p), 2)

    def test_truncated_plist_exit_2(self):
        full = plistlib.dumps({"flutter.token": "x"})
        p = self.write("t.plist", full[: len(full) // 2])
        self.assertEqual(rc(p), 2)


if __name__ == "__main__":
    unittest.main()
