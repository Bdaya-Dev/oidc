"""Tests for tool/ci/ios_sim_levers.py (run: python3 -m unittest tool/ci/test_ios_sim_levers.py)."""

import json
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import ios_sim_levers as levers  # noqa: E402

UDID = "SIM-1"
BOTH = {"apsd_off": True, "reduce_motion": True}
APSD_ONLY = {"apsd_off": True, "reduce_motion": False}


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
        record = levers.apply(UDID, reduce_motion=True, run=sim)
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
        record = levers.apply(UDID, reduce_motion=True, run=FakeSim(print_apsd=(0, "")))
        self.assertFalse(record["ok"])
        self.assertIn("apsd", " ".join(record["problems"]))

    def test_reduce_motion_not_read_back_fails(self):
        record = levers.apply(UDID, reduce_motion=True, run=FakeSim(read_motion=(0, "0\n")))
        self.assertFalse(record["ok"])
        self.assertIn("Reduce Motion", " ".join(record["problems"]))

    def test_reduce_motion_write_error_fails(self):
        record = levers.apply(UDID, reduce_motion=True, run=FakeSim(write_motion=(1, "")))
        self.assertFalse(record["ok"])
        self.assertIn("Reduce Motion", " ".join(record["problems"]))


# The light leg's lifecycle scenarios exercise the real sheet present and
# dismiss timing, so only the heavy leg turns Reduce Motion on.
class PerLegTest(unittest.TestCase):
    unset_motion = (1, "The domain/default pair does not exist\n")

    def test_apsd_only_leg_never_touches_reduce_motion(self):
        sim = FakeSim(read_motion=self.unset_motion)
        record = levers.apply(UDID, reduce_motion=False, run=sim)
        self.assertTrue(record["ok"], record)
        self.assertEqual(record["expected"], APSD_ONLY)
        self.assertNotIn(FakeSim.write_motion, sim.calls)
        self.assertEqual(record["reduce_motion"]["on"], False)

    def test_heavy_leg_expects_both(self):
        record = levers.apply(UDID, reduce_motion=True, run=FakeSim())
        self.assertEqual(record["expected"], BOTH)
        self.assertEqual(record["reduce_motion"]["on"], True)

    def test_apsd_only_leg_fails_when_reduce_motion_is_on(self):
        record = levers.apply(UDID, reduce_motion=False, run=FakeSim())
        self.assertFalse(record["ok"])
        self.assertIn("Reduce Motion", " ".join(record["problems"]))

    def test_verify_fails_when_reduce_motion_turned_on_in_an_apsd_only_leg(self):
        record = levers.verify(UDID, APSD_ONLY, run=FakeSim())
        self.assertFalse(record["ok"])
        self.assertIn("Reduce Motion", " ".join(record["problems"]))

    def test_verify_passes_an_apsd_only_leg_that_held(self):
        record = levers.verify(UDID, APSD_ONLY, run=FakeSim(read_motion=self.unset_motion))
        self.assertTrue(record["ok"], record)

    def test_verify_fails_when_reduce_motion_was_reset_in_the_heavy_leg(self):
        record = levers.verify(UDID, BOTH, run=FakeSim(read_motion=(0, "0\n")))
        self.assertFalse(record["ok"])

    def test_verify_checks_the_set_the_apply_record_expects(self):
        with tempfile.TemporaryDirectory() as d:
            out = pathlib.Path(d) / "lever.json"
            unset = FakeSim(read_motion=self.unset_motion)
            self.assertEqual(
                levers.main(["apply", "--udid", UDID, "--out", str(out)], run=unset), 0
            )
            self.assertEqual(
                levers.main(["verify", "--udid", UDID, "--out", str(out)], run=FakeSim()), 1
            )
            data = json.loads(out.read_text(encoding="utf-8"))
            self.assertEqual(data["apply"]["expected"], APSD_ONLY)
            self.assertEqual(data["end"]["expected"], APSD_ONLY)


class VerifyTest(unittest.TestCase):
    def test_levers_that_held_pass(self):
        record = levers.verify(UDID, BOTH, run=FakeSim())
        self.assertTrue(record["ok"], record)

    def test_apsd_back_at_the_end_fails(self):
        record = levers.verify(UDID, BOTH, run=FakeSim(print_apsd=(0, "")))
        self.assertFalse(record["ok"])
        self.assertIn("apsd", " ".join(record["problems"]))

    def test_verify_only_reads(self):
        sim = FakeSim()
        levers.verify(UDID, BOTH, run=sim)
        self.assertEqual(set(sim.calls), {FakeSim.print_apsd, FakeSim.read_motion})


class MainTest(unittest.TestCase):
    def test_apply_then_verify_write_one_record_and_exit_codes(self):
        with tempfile.TemporaryDirectory() as d:
            out = pathlib.Path(d) / "lever.json"
            rc = levers.main(
                ["apply", "--reduce-motion", "--udid", UDID, "--out", str(out)], run=FakeSim()
            )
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
            rc = levers.main(["apply", "--reduce-motion", "--udid", UDID, "--out", str(out)],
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
