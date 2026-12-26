"""Tests for tool/ci/merge_lcov.py, which builds the final-coverage artifact
from the per-flag lcov files."""

import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "merge_lcov.py")


def block(path, *lines):
    return "".join(f"{line}\n" for line in [f"SF:{path}", *lines, "end_of_record"])


class MergeLcovTest(unittest.TestCase):
    def run_(self, *texts):
        with tempfile.TemporaryDirectory() as d:
            paths = []
            for i, text in enumerate(texts):
                paths.append(os.path.join(d, f"{i}.info"))
                with open(paths[-1], "w", encoding="utf-8", newline="") as f:
                    f.write(text)
            out = os.path.join(d, "out.info")
            r = subprocess.run([sys.executable, SCRIPT, out, *paths], capture_output=True, text=True)
            merged = None
            if os.path.exists(out):
                with open(out, encoding="utf-8", newline="") as f:
                    merged = f.read()
            return r, merged

    def assertMerged(self, texts, expected):
        r, merged = self.run_(*texts)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(merged, expected)

    def test_one_block_per_path_with_line_hits_summed(self):
        self.assertMerged(
            [block("a.dart", "DA:1,1", "DA:3,0", "LF:2", "LH:1") + block("b.dart", "DA:1,0", "LF:1", "LH:0"),
             block("a.dart", "DA:1,2", "DA:2,0", "DA:3,0", "LF:3", "LH:1")],
            block("a.dart", "DA:1,3", "DA:2,0", "DA:3,0", "LF:3", "LH:1")
            + block("b.dart", "DA:1,0", "LF:1", "LH:0"))

    def test_a_path_repeated_in_one_file_is_merged(self):
        self.assertMerged([block("a.dart", "DA:1,0") + block("a.dart", "DA:1,4")],
                          block("a.dart", "DA:1,4", "LF:1", "LH:1"))

    def test_branches_are_merged(self):
        # "-" means the branch's block never ran, which is not the same as 0.
        self.assertMerged(
            [block("a.dart", "DA:1,1", "BRDA:1,0,0,-", "BRDA:1,0,1,-", "BRDA:1,0,2,0"),
             block("a.dart", "DA:1,1", "BRDA:1,0,0,2", "BRDA:1,0,1,-", "BRDA:1,0,2,-", "BRDA:9,0,0,1")],
            block("a.dart", "DA:1,2", "LF:1", "LH:1", "BRDA:1,0,0,2", "BRDA:1,0,1,-", "BRDA:1,0,2,0",
                  "BRDA:9,0,0,1", "BRF:4", "BRH:2"))

    def test_functions_are_merged(self):
        self.assertMerged(
            [block("a.dart", "FN:1,f", "FN:5,g", "FNDA:1,f", "FNDA:0,g", "FNF:2", "FNH:1", "DA:1,1"),
             block("a.dart", "FN:1,f", "FNDA:3,f", "DA:1,1")],
            block("a.dart", "FN:1,f", "FN:5,g", "FNDA:4,f", "FNDA:0,g", "FNF:2", "FNH:1", "DA:1,2",
                  "LF:1", "LH:1"))

    def test_test_names_and_blank_lines_are_dropped(self):
        self.assertMerged(["TN:\n\n" + block("a.dart", "DA:1,1")], block("a.dart", "DA:1,1", "LF:1", "LH:1"))

    def test_what_it_cannot_merge_fails(self):
        for name, text in [("unknown record", block("a.dart", "XYZ:1")),
                           ("data outside a block", "DA:1,1\n"),
                           ("unterminated block", "SF:a.dart\nDA:1,1\n"),
                           ("block inside a block", "SF:a.dart\nSF:b.dart\nend_of_record\n"),
                           ("bad count", block("a.dart", "DA:1,x"))]:
            with self.subTest(name):
                r, merged = self.run_(block("z.dart", "DA:1,1"), text)
                self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
                self.assertIn("1.info", r.stdout)
                self.assertIsNone(merged)


if __name__ == "__main__":
    unittest.main()
