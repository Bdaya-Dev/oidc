"""Tests for tool/ci/ios_sim_levers.py (run: python3 -m unittest tool/ci/test_ios_sim_levers.py)."""

import json
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import ios_sim_levers as levers  # noqa: E402

UDID = "SIM-1"


def spawn(*args):
    return ("xcrun", "simctl", "spawn", UDID, *args)


class FakeSim:
    """Answers simctl spawn calls from a table; records every call."""

    def __init__(self, **overrides):
        self.table = {
            spawn("launchctl", "disable", "system/com.apple.apsd"): (0, ""),
            spawn("launchctl", "bootout", "system/com.apple.apsd"): (0, ""),
            spawn("launchctl", "print", "system/com.apple.apsd"): (113, ""),
            spawn("defaults", "write", "com.apple.Accessibility",
                  "ReduceMotionEnabled", "-bool", "true"): (0, ""),
            spawn("notifyutil", "-p",
                  "com.apple.accessibility.reduce.motion.status"): (0, ""),
            spawn("defaults", "read", "com.apple.Accessibility",
                  "ReduceMotionEnabled"): (0, "1\n"),
        }
        for key, value in overrides.items():
            self.table[getattr(self, key)] = value
        self.calls = []

    print_apsd = spawn("launchctl", "print", "system/com.apple.apsd")
    write_motion = spawn("defaults", "write", "com.apple.Accessibility",
                         "ReduceMotionEnabled", "-bool", "true")
    read_motion = spawn("defaults", "read", "com.apple.Accessibility",
                        "ReduceMotionEnabled")

    def __call__(self, args):
        self.calls.append(tuple(args))
        return self.table[tuple(args)]


class ApplyTest(unittest.TestCase):
    def test_both_levers_take_effect(self):
        sim = FakeSim()
        record = levers.apply(UDID, run=sim)
        self.assertTrue(record["ok"], record)
        self.assertEqual(record["schema"], "oidc.ios_sim_levers/1")
        self.assertEqual(record["apsd"]["print_rc"], 113)
        self.assertEqual(record["reduce_motion"]["read"], "1")
        self.assertEqual(record["problems"], [])
        # apsd is disabled before it is booted out, so launchd cannot
        # restart it on demand.
        disable = sim.calls.index(spawn("launchctl", "disable", "system/com.apple.apsd"))
        bootout = sim.calls.index(spawn("launchctl", "bootout", "system/com.apple.apsd"))
        self.assertLess(disable, bootout)

    def test_apsd_still_loaded_fails(self):
        record = levers.apply(UDID, run=FakeSim(print_apsd=(0, "")))
        self.assertFalse(record["ok"])
        self.assertIn("apsd", " ".join(record["problems"]))

    def test_reduce_motion_not_read_back_fails(self):
        record = levers.apply(UDID, run=FakeSim(read_motion=(0, "0\n")))
        self.assertFalse(record["ok"])
        self.assertIn("Reduce Motion", " ".join(record["problems"]))

    def test_reduce_motion_write_error_fails(self):
        record = levers.apply(UDID, run=FakeSim(write_motion=(1, "")))
        self.assertFalse(record["ok"])
        self.assertIn("Reduce Motion", " ".join(record["problems"]))


class VerifyTest(unittest.TestCase):
    def test_levers_that_held_pass(self):
        record = levers.verify(UDID, run=FakeSim())
        self.assertTrue(record["ok"], record)

    def test_apsd_back_at_the_end_fails(self):
        record = levers.verify(UDID, run=FakeSim(print_apsd=(0, "")))
        self.assertFalse(record["ok"])
        self.assertIn("apsd", " ".join(record["problems"]))

    def test_verify_only_reads(self):
        sim = FakeSim()
        levers.verify(UDID, run=sim)
        self.assertEqual(set(sim.calls), {FakeSim.print_apsd, FakeSim.read_motion})


class MainTest(unittest.TestCase):
    def test_apply_then_verify_write_one_record_and_exit_codes(self):
        with tempfile.TemporaryDirectory() as d:
            out = pathlib.Path(d) / "lever.json"
            rc = levers.main(["apply", "--udid", UDID, "--out", str(out)], run=FakeSim())
            self.assertEqual(rc, 0)
            rc = levers.main(["verify", "--udid", UDID, "--out", str(out)],
                             run=FakeSim(print_apsd=(0, "")))
            self.assertEqual(rc, 1)
            data = json.loads(out.read_text(encoding="utf-8"))
            self.assertTrue(data["apply"]["ok"])
            self.assertFalse(data["end"]["ok"])

    def test_failed_apply_exits_1(self):
        with tempfile.TemporaryDirectory() as d:
            out = pathlib.Path(d) / "lever.json"
            rc = levers.main(["apply", "--udid", UDID, "--out", str(out)],
                             run=FakeSim(read_motion=(1, "")))
            self.assertEqual(rc, 1)
            self.assertFalse(json.loads(out.read_text(encoding="utf-8"))["apply"]["ok"])

    def test_verify_without_apply_record_fails(self):
        with tempfile.TemporaryDirectory() as d:
            out = pathlib.Path(d) / "lever.json"
            rc = levers.main(["verify", "--udid", UDID, "--out", str(out)], run=FakeSim())
            self.assertEqual(rc, 1)


if __name__ == "__main__":
    unittest.main()
