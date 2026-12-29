"""Self-test for ios_webkit_log.sh, with a stand-in for xcrun.

Run: python3 -m unittest tool/ci/test_ios_webkit_log.py
"""

import gzip
import json
import os
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "ios_webkit_log.sh")

# Records its arguments, prints the column header `log show` always prints and
# FAKE_LINES events, and exits with FAKE_EXIT. The count of the GPU process's
# ends is the only read as ndjson: it gets FAKE_GPU, and FAKE_END as last line.
FAKE_XCRUN = """#!/usr/bin/env bash
if [[ " $* " == *" ndjson "* ]]; then
  printf '%s\\n' "$FAKE_GPU" "$FAKE_END"
  exit "$FAKE_EXIT"
fi
printf '%s\\n' "$@" > "$FAKE_ARGS"
echo "Timestamp               Ty Process[PID:TID]"
for i in $(seq 1 "$FAKE_LINES"); do echo "2026-12-28 03:01:00.000 line $i"; done
exit "$FAKE_EXIT"
"""


@unittest.skipIf(os.name == "nt", "needs bash with a POSIX PATH")
class WebKitLogTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.bin = tempfile.mkdtemp()
        fake = os.path.join(self.bin, "xcrun")
        with open(fake, "w", newline="\n") as f:
            f.write(FAKE_XCRUN)
        os.chmod(fake, 0o755)
        self.args = os.path.join(self.bin, "args")
        self.kept = os.path.join(self.dir, "webkit.log.gz")

    def run_script(self, tests="success", sheets="success", lines=3, code=0, gpu="",
                   end='{"count":1,"finished":1}'):
        env = dict(
            os.environ,
            PATH=self.bin + os.pathsep + os.environ["PATH"],
            FAKE_ARGS=self.args,
            FAKE_LINES=str(lines),
            FAKE_EXIT=str(code),
            FAKE_GPU=gpu,
            FAKE_END=end,
        )
        r = subprocess.run(
            ["bash", SCRIPT, self.dir, "UDID-1", tests, sheets],
            env=env, capture_output=True, text=True,
        )
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        return r

    def report(self, name, **fields):
        with open(os.path.join(self.dir, name), "w") as f:
            json.dump({"result": "passed", **fields}, f)

    def verdict(self, stalls):
        self.report("ios-sheet-runs.json", simulator_stalls=stalls)

    def gpu_exits(self):
        with open(os.path.join(self.dir, "webkit-gpu.json")) as f:
            return json.load(f)["exits"]

    def lines(self):
        with gzip.open(self.kept, "rt") as f:
            return f.read().splitlines()

    def test_a_healthy_run_keeps_nothing(self):
        self.verdict([])
        self.report("conformance-reruns.json", reruns=0, sign_out_repeats=0)
        self.run_script()
        self.assertFalse(os.path.exists(self.kept))
        self.assertFalse(os.path.exists(self.args))

    def test_failed_tests_keep_the_lines(self):
        self.run_script(tests="failure", sheets="skipped")
        kept = self.lines()
        self.assertEqual(len(kept), 4)
        self.assertEqual(kept[-1], "2026-12-28 03:01:00.000 line 3")
        self.assertFalse(os.path.exists(os.path.join(self.dir, "webkit.log")))

    def test_the_header_is_not_counted(self):
        r = self.run_script(tests="failure")
        self.assertIn("WebKit lines kept: 3", r.stdout)
        self.assertNotIn("::warning::", r.stdout)

    def test_an_empty_read_says_so(self):
        r = self.run_script(tests="failure", lines=0)
        self.assertIn("::warning::the simulator's log holds none", r.stdout)
        self.assertNotIn("lines kept", r.stdout)

    def test_a_failed_sheet_check_keeps_the_lines(self):
        self.run_script(sheets="failure")
        self.assertTrue(os.path.exists(self.kept))

    def test_a_run_left_open_keeps_the_lines(self):
        self.verdict([{"run": "unseen_sheet_run 2"}])
        self.run_script()
        self.assertTrue(os.path.exists(self.kept))

    def test_a_run_that_lost_a_page_keeps_the_lines(self):
        for field in ("reruns", "sign_out_repeats"):
            with self.subTest(field):
                self.report("conformance-reruns.json", **{field: 1})
                self.run_script()
                self.assertTrue(os.path.exists(self.kept))
                os.remove(self.kept)

    def test_every_run_counts_the_gpu_process_ends(self):
        lines = "\n".join(
            json.dumps({
                "eventMessage": f"0x1 - WebProcessPool::gpuProcessDidExit: PID={pid}, reason={reason}",
            })
            for pid, reason in ((10, "Crash"), (10, "Crash"), (11, "Crash"), (12, "IdleExit"))
        )
        r = self.run_script(gpu=lines)
        # PID 10 has a line from each of two process pools.
        self.assertEqual(self.gpu_exits(), {"Crash": 2, "IdleExit": 1})
        self.assertIn('"Crash": 2', r.stdout)
        self.assertFalse(os.path.exists(self.kept))

    def test_no_gpu_process_end_counts_as_none(self):
        self.run_script()
        self.assertEqual(self.gpu_exits(), {})

    def test_a_failed_count_warns_and_leaves_no_file(self):
        r = self.run_script(code=1)
        self.assertIn("::warning::could not count", r.stdout)
        self.assertFalse(os.path.exists(os.path.join(self.dir, "webkit-gpu.json")))

    def test_a_count_that_was_cut_off_is_no_count(self):
        r = self.run_script(end="")
        self.assertIn("::warning::could not count", r.stdout)
        self.assertFalse(os.path.exists(os.path.join(self.dir, "webkit-gpu.json")))

    def test_only_named_messages_are_read(self):
        self.run_script(tests="failure")
        with open(self.args) as f:
            args = f.read().splitlines()
        self.assertEqual(args[:4], ["simctl", "spawn", "UDID-1", "log"])
        predicate = args[args.index("--predicate") + 1]
        for name in (
            "loadRequest",
            "didStartProvisionalLoadForFrame",
            "didFailProvisionalLoadForFrame",
            "didCommitLoadForFrame",
            "didFinishLoadForFrame",
            "didFailLoadForFrame",
            "processDidTerminate",
        ):
            self.assertIn(f'"WebPageProxy::{name}"', predicate)
        for name in ("didFinishLaunching", "processDidTerminateOrFailedToLaunch"):
            self.assertIn(f'"WebProcessProxy::{name}"', predicate)
        for name in (
            "startNetworkLoad",
            "willSendRedirectedRequest",
            "didReceiveResponse",
            "didFinishLoading",
            "didFailLoading",
        ):
            self.assertIn(f'"NetworkResourceLoader::{name}"', predicate)
        for name in (
            "didFinishLaunching",
            "didBecomeUnresponsive",
            "childConnectionDidBecomeUnresponsive",
            "gpuProcessExited",
        ):
            self.assertIn(f'"GPUProcessProxy::{name}"', predicate)
        self.assertIn('"WebProcessPool::gpuProcessDidExit"', predicate)
        self.assertIn('"com.apple.WebKit.GPU" AND (', predicate)
        self.assertIn('"termination reported by launchd"', predicate)
        self.assertIn('"isMainResource=1" AND (', predicate)
        self.assertNotIn("subsystem", predicate)

    def test_only_the_newest_lines_are_kept(self):
        self.run_script(tests="failure", lines=4100)
        kept = self.lines()
        self.assertEqual(len(kept), 4000)
        self.assertEqual(kept[-1], "2026-12-28 03:01:00.000 line 4100")

    def test_a_failed_read_warns_and_does_not_fail_the_job(self):
        r = self.run_script(tests="failure", code=1)
        self.assertIn("::warning::", r.stdout)
        self.assertTrue(os.path.exists(self.kept))


if __name__ == "__main__":
    unittest.main()
