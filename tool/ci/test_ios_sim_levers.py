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
    """Answers simctl spawn calls from a table; records every call.

    apsd is loaded until a successful bootout, so `launchctl print` answers 0
    before and 113 after, unless an override fixes its answer. An override
    value that is an exception is raised instead of answered.
    """

    def __init__(self, **overrides):
        self.table = {
            self.disable_apsd: (0, ""),
            self.bootout_apsd: (0, ""),
            self.write_motion: (0, ""),
            spawn("notifyutil", "-p",
                  "com.apple.accessibility.reduce.motion.status"): (0, ""),
            self.read_motion: (0, "1\n"),
        }
        self.print_override = overrides.pop("print_apsd", None)
        for key, value in overrides.items():
            self.table[getattr(self, key)] = value
        self.apsd_loaded = True
        self.calls = []

    disable_apsd = spawn("launchctl", "disable", "system/com.apple.apsd")
    bootout_apsd = spawn("launchctl", "bootout", "system/com.apple.apsd")
    print_apsd = spawn("launchctl", "print", "system/com.apple.apsd")
    write_motion = spawn("defaults", "write", "com.apple.Accessibility",
                         "ReduceMotionEnabled", "-bool", "true")
    read_motion = spawn("defaults", "read", "com.apple.Accessibility",
                        "ReduceMotionEnabled")

    def __call__(self, args):
        args = tuple(args)
        self.calls.append(args)
        if args == self.print_apsd:
            if self.print_override is not None:
                return self.print_override
            return (0, "") if self.apsd_loaded else (113, "")
        answer = self.table[args]
        if isinstance(answer, BaseException):
            raise answer
        if args == self.bootout_apsd and answer[0] == 0:
            self.apsd_loaded = False
        return answer


class LoadedAtStart(FakeSim):
    """A simulator in the state verify sees: apsd already booted out."""

    def __init__(self, **overrides):
        super().__init__(**overrides)
        self.apsd_loaded = False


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
        record = levers.verify(UDID, APSD_ONLY, run=LoadedAtStart())
        self.assertFalse(record["ok"])
        self.assertIn("Reduce Motion", " ".join(record["problems"]))

    def test_verify_passes_an_apsd_only_leg_that_held(self):
        record = levers.verify(UDID, APSD_ONLY, run=LoadedAtStart(read_motion=self.unset_motion))
        self.assertTrue(record["ok"], record)

    def test_verify_fails_when_reduce_motion_was_reset_in_the_heavy_leg(self):
        record = levers.verify(UDID, BOTH, run=LoadedAtStart(read_motion=(0, "0\n")))
        self.assertFalse(record["ok"])

    def test_verify_checks_the_set_the_apply_record_expects(self):
        with tempfile.TemporaryDirectory() as d:
            out = pathlib.Path(d) / "lever.json"
            unset = FakeSim(read_motion=self.unset_motion)
            self.assertEqual(
                levers.main(["apply", "--udid", UDID, "--out", str(out)], run=unset), 0
            )
            self.assertEqual(
                levers.main(["verify", "--udid", UDID, "--out", str(out)], run=LoadedAtStart()), 1
            )
            data = json.loads(out.read_text(encoding="utf-8"))
            self.assertEqual(data["apply"]["expected"], APSD_ONLY)
            self.assertEqual(data["end"]["expected"], APSD_ONLY)


class VerifyTest(unittest.TestCase):
    def test_levers_that_held_pass(self):
        record = levers.verify(UDID, BOTH, run=LoadedAtStart())
        self.assertTrue(record["ok"], record)

    def test_apsd_back_at_the_end_fails(self):
        record = levers.verify(UDID, BOTH, run=FakeSim(print_apsd=(0, "")))
        self.assertFalse(record["ok"])
        self.assertIn("apsd", " ".join(record["problems"]))

    def test_verify_only_reads(self):
        sim = LoadedAtStart()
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
            rc = levers.main(["verify", "--udid", UDID, "--out", str(out)], run=LoadedAtStart())
            self.assertEqual(rc, 1)


# review-649 advisories: a renamed service, an unreadable preference and a
# hung or failing simctl must all fail closed and still leave a record.
class FailClosedTest(unittest.TestCase):
    def test_unknown_service_label_fails(self):
        # print exits 113 for a label launchd never had, so 113 after bootout
        # proves nothing unless apsd was loaded before it.
        sim = FakeSim(print_apsd=(113, ""), bootout_apsd=(113, ""), disable_apsd=(0, ""))
        record = levers.apply(UDID, reduce_motion=False, run=sim)
        self.assertFalse(record["ok"])
        self.assertIn("apsd was not loaded", " ".join(record["problems"]))

    def test_records_print_before_bootout(self):
        record = levers.apply(UDID, reduce_motion=True, run=FakeSim())
        self.assertTrue(record["ok"], record)
        self.assertEqual(record["apsd"]["print_rc_before"], 0)

    def test_failed_disable_fails(self):
        record = levers.apply(UDID, reduce_motion=True, run=FakeSim(disable_apsd=(1, "")))
        self.assertFalse(record["ok"])
        self.assertIn("disable", " ".join(record["problems"]))

    def test_failed_bootout_fails(self):
        record = levers.apply(UDID, reduce_motion=True, run=FakeSim(bootout_apsd=(5, "")))
        self.assertFalse(record["ok"])
        self.assertIn("bootout", " ".join(record["problems"]))

    def test_unreadable_reduce_motion_fails_in_an_apsd_only_leg(self):
        sim = FakeSim(read_motion=(1, "simctl: device not booted\n"))
        record = levers.apply(UDID, reduce_motion=False, run=sim)
        self.assertFalse(record["ok"])
        self.assertIn("cannot read Reduce Motion", " ".join(record["problems"]))

    def test_explicit_zero_counts_as_off(self):
        record = levers.apply(UDID, reduce_motion=False, run=FakeSim(read_motion=(0, "0\n")))
        self.assertTrue(record["ok"], record)
        self.assertEqual(record["reduce_motion"]["on"], False)

    def test_run_command_times_out_instead_of_hanging(self):
        rc, out = levers.run_command(
            [sys.executable, "-c", "import time; time.sleep(5)"], timeout=0.5
        )
        self.assertNotEqual(rc, 0)
        self.assertIn("timed out", out)

    def test_run_command_reports_a_missing_program(self):
        rc, out = levers.run_command(["/nonexistent/simctl-xyz"])
        self.assertNotEqual(rc, 0)

    def test_run_command_keeps_stderr(self):
        rc, out = levers.run_command(
            [sys.executable, "-c", "import sys; sys.stderr.write('does not exist')"]
        )
        self.assertIn("does not exist", out)

    def test_an_exception_still_writes_a_failing_record(self):
        with tempfile.TemporaryDirectory() as d:
            out = pathlib.Path(d) / "lever.json"
            rc = levers.main(
                ["apply", "--udid", UDID, "--out", str(out)],
                run=FakeSim(disable_apsd=RuntimeError("boom")),
            )
            self.assertEqual(rc, 1)
            data = json.loads(out.read_text(encoding="utf-8"))
            self.assertFalse(data["apply"]["ok"])
            self.assertIn("boom", " ".join(data["apply"]["problems"]))


# A failed notification, a verify that raises after a good apply, and a record
# file whose root is not an object must each fail with a correct record.
class RecordEdgesTest(unittest.TestCase):
    notify = spawn("notifyutil", "-p", "com.apple.accessibility.reduce.motion.status")

    def test_failed_reduce_motion_notification_fails(self):
        sim = FakeSim()
        sim.table[self.notify] = (1, "notifyutil: failed")
        record = levers.apply(UDID, reduce_motion=True, run=sim)
        self.assertFalse(record["ok"])
        self.assertEqual(record["reduce_motion"]["notify_rc"], 1)
        self.assertIn("notif", " ".join(record["problems"]))

    def test_verify_that_raises_keeps_the_apply_expectation(self):
        with tempfile.TemporaryDirectory() as d:
            out = pathlib.Path(d) / "lever.json"
            rc = levers.main(
                ["apply", "--reduce-motion", "--udid", UDID, "--out", str(out)], run=FakeSim()
            )
            self.assertEqual(rc, 0)
            rc = levers.main(
                ["verify", "--udid", UDID, "--out", str(out)],
                run=LoadedAtStart(read_motion=RuntimeError("boom")),
            )
            self.assertEqual(rc, 1)
            data = json.loads(out.read_text(encoding="utf-8"))
            self.assertEqual(data["end"]["expected"], BOTH)
            self.assertFalse(data["end"]["ok"])
            self.assertIn("boom", " ".join(data["end"]["problems"]))

    def test_undecodable_output_is_kept_not_raised(self):
        rc, out = levers.run_command(
            [sys.executable, "-c", "import sys; sys.stdout.buffer.write(b'\\xff\\xfe ok')"]
        )
        self.assertEqual(rc, 0)
        self.assertIn("ok", out)

    def test_record_file_with_a_non_object_root_still_gets_an_end_record(self):
        for root in ("[]", "null", "3"):
            with self.subTest(root=root), tempfile.TemporaryDirectory() as d:
                out = pathlib.Path(d) / "lever.json"
                out.write_text(root, encoding="utf-8")
                rc = levers.main(["verify", "--udid", UDID, "--out", str(out)], run=LoadedAtStart())
                self.assertEqual(rc, 1)
                data = json.loads(out.read_text(encoding="utf-8"))
                self.assertFalse(data["end"]["ok"])
                self.assertIn("no apply record", " ".join(data["end"]["problems"]))


if __name__ == "__main__":
    unittest.main()
