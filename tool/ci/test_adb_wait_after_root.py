"""Self-test for adb_wait_after_root.sh, run against a fake `adb`.

Run: python3 -m unittest tool/ci/test_adb_wait_after_root.py

The fake adb is a stub executable first on PATH. It answers `root` and
`shell getprop sys.boot_completed` from files in a state directory, and counts
the polls there. Each test chooses how many polls find adbd not ready, and what
"not ready" looks like, before it answers `1`.

The tests assert on that poll count and on the script's outcome, never on how
many polls fit into a time limit, so a slow runner cannot fail them. The one
timing assertion is a lower bound: the script must not give up early.
"""

import os
import shutil
import subprocess
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "adb_wait_after_root.sh")
BASH = shutil.which("bash")

STUB = r"""#!/usr/bin/env bash
# Fake adb. State lives in $FAKE_ADB_STATE.
state="$FAKE_ADB_STATE"
echo "$*" >> "$state/calls.txt"
if [ "$1" = "-s" ]; then shift 2; fi
case "$1" in
  root)
    if [ -f "$state/align_root" ]; then
      # Return late in a wall-clock second, where a deadline counted in whole
      # seconds is furthest from the real time, and record when that was.
      until [ "$(date +%1N)" -ge 7 ]; do sleep 0.02; done
      date +%s.%N > "$state/root_done"
    fi
    exit "$(cat "$state/root_rc")"
    ;;
  shell)
    n=$(( $(cat "$state/polls") + 1 ))
    echo "$n" > "$state/polls"
    # The first `not_ready` polls answer as `mode` says; later ones answer 1.
    if [ "$n" -le "$(cat "$state/not_ready")" ]; then
      case "$(cat "$state/mode")" in
        offline) echo "error: device offline" >&2; exit 1 ;;
        rc1_prints1) echo 1; exit 1 ;;
        ok_prints0) echo 0; exit 0 ;;
        ok_empty) exit 0 ;;
      esac
      exit 3
    fi
    printf '1\r\n'
    exit 0
    ;;
esac
exit 3
"""


class AdbWaitAfterRootTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.state = os.path.join(self.tmp.name, "state")
        self.bin = os.path.join(self.tmp.name, "bin")
        os.mkdir(self.state)
        os.mkdir(self.bin)
        stub = os.path.join(self.bin, "adb")
        with open(stub, "w", newline="\n") as f:
            f.write(STUB)
        os.chmod(stub, 0o755)
        self.set("polls", "0")
        self.set("root_rc", "0")
        self.set("mode", "offline")

    def set(self, name, value):
        with open(os.path.join(self.state, name), "w", newline="\n") as f:
            f.write(value + "\n")

    def polls(self):
        with open(os.path.join(self.state, "polls")) as f:
            return int(f.read())

    def env(self, with_stub=True):
        env = dict(os.environ)
        env["FAKE_ADB_STATE"] = self.state
        env["RUNNER_TEMP"] = self.tmp.name
        env["ADB_WAIT_INTERVAL"] = "0.1"
        if with_stub:
            env["PATH"] = self.bin + os.pathsep + env["PATH"]
        return env

    def run_script(self, wait="60", env=None):
        env = env or self.env()
        env["ADB_WAIT_SECONDS"] = wait
        return subprocess.run(
            [BASH, SCRIPT, "emulator-5554"],
            env=env,
            capture_output=True,
            text=True,
            timeout=120,
        )

    def test_stub_is_first_on_path(self):
        # On Windows Git Bash a `C:/...` PATH entry splits on the colon and the
        # real adb would run. Fail loudly instead of testing the wrong binary.
        r = subprocess.run(
            [BASH, "-c", "adb -s x root; echo rc=$?; command -v adb"],
            env=self.env(),
            capture_output=True,
            text=True,
        )
        self.assertIn("rc=0", r.stdout)
        with open(os.path.join(self.state, "calls.txt")) as f:
            self.assertEqual(f.read().strip(), "-s x root")

    def assert_polls_until_ready(self, mode, not_ready=5):
        # Ready on poll not_ready + 1. A script that takes one of the earlier
        # answers as success, or stops polling before the limit, fails here.
        # The 60 s limit only stops a broken run from hanging the suite.
        self.set("mode", mode)
        self.set("not_ready", str(not_ready))
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.polls(), not_ready + 1)
        self.assertIn(
            f"adbd on emulator-5554 answered after {not_ready + 1} poll(s)",
            r.stdout,
        )

    def test_adbd_back_after_n_polls(self):
        self.assert_polls_until_ready("offline")
        with open(os.path.join(self.state, "calls.txt")) as f:
            self.assertIn("-s emulator-5554 root", f.read())

    def test_exit_0_with_output_0_keeps_polling(self):
        # Success needs adb exit 0 AND the value 1, so this is not success.
        self.assert_polls_until_ready("ok_prints0")

    def test_exit_0_with_empty_output_keeps_polling(self):
        self.assert_polls_until_ready("ok_empty")

    def test_nonzero_exit_printing_1_keeps_polling(self):
        # Success needs adb exit 0 AND the value 1, so this is not success.
        self.assert_polls_until_ready("rc1_prints1")

    def assert_gave_up(self, r, limit):
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        # The error line reports as many polls as adb received, and adb's own
        # exit status and stderr.
        self.assertGreaterEqual(self.polls(), 1)
        self.assertIn(
            f"::error::emulator-5554 did not answer adb shell within {limit}s "
            f"after adb root ({self.polls()} polls; last adb exit 1, "
            "stderr: 'error: device offline ",
            r.stdout,
        )

    def test_adbd_never_back_gives_up_after_the_whole_limit(self):
        self.set("not_ready", "100000")
        self.set("align_root", "1")
        r = self.run_script(wait="2")
        ended = time.time()
        self.assert_gave_up(r, 2)
        with open(os.path.join(self.state, "root_done")) as f:
            waited = ended - float(f.read())
        # A lower bound only: a slow machine makes `waited` longer, not shorter.
        self.assertGreaterEqual(waited, 2.0)

    def test_failing_adb_root_is_only_a_warning(self):
        self.set("not_ready", "100000")
        self.set("root_rc", "1")
        r = self.run_script(wait="1")
        self.assert_gave_up(r, 1)
        self.assertIn("::warning::adb root on emulator-5554 exited 1", r.stdout)

    def test_adb_missing_fails_fast(self):
        env = self.env(with_stub=False)
        env["PATH"] = os.path.dirname(BASH)
        r = self.run_script(env=env)
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("::error::", r.stdout)

    def test_missing_argument_is_usage_error(self):
        r = subprocess.run([BASH, SCRIPT], capture_output=True, text=True)
        self.assertEqual(r.returncode, 2)


if __name__ == "__main__":
    unittest.main()
