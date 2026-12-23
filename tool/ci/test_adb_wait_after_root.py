"""Self-test for adb_wait_after_root.sh, run against a fake `adb`.

Run: python3 -m unittest tool/ci/test_adb_wait_after_root.py

The fake adb is a stub executable first on PATH. It answers `root` and
`shell getprop sys.boot_completed` from files in a state directory, so each
test chooses how many polls find adbd still down before it answers `1`, or
makes adb fail outright.
"""

import os
import shutil
import subprocess
import tempfile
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
    exit "$(cat "$state/root_rc")"
    ;;
  shell)
    n=$(( $(cat "$state/polls") + 1 ))
    echo "$n" > "$state/polls"
    mode="$(cat "$state/mode")"
    if [ "$mode" = "adb_error" ]; then
      echo "error: device offline" >&2
      exit 1
    fi
    case "$mode" in
      rc1_prints1) echo 1; exit 1 ;;
      ok_prints0) echo 0; exit 0 ;;
      ok_empty) exit 0 ;;
    esac
    # mode is the number of polls that find adbd still down.
    if [ "$n" -le "$mode" ]; then
      echo "error: closed" >&2
      exit 1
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

    def run_script(self, wait="30", env=None):
        env = env or self.env()
        env["ADB_WAIT_SECONDS"] = wait
        return subprocess.run(
            [BASH, SCRIPT, "emulator-5554"],
            env=env,
            capture_output=True,
            text=True,
            timeout=60,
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

    def test_adbd_back_after_n_polls(self):
        self.set("mode", "3")
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.polls(), 4)
        with open(os.path.join(self.state, "calls.txt")) as f:
            self.assertIn("-s emulator-5554 root", f.read())

    def test_adbd_never_back_times_out_with_error(self):
        self.set("mode", "100000")
        r = self.run_script(wait="2")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("::error::", r.stdout)
        self.assertIn("emulator-5554", r.stdout)
        self.assertIn("within 2s", r.stdout)
        self.assertGreater(self.polls(), 2)

    def test_adb_errors_every_call(self):
        self.set("mode", "adb_error")
        self.set("root_rc", "1")
        r = self.run_script(wait="2")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("::error::", r.stdout)
        # adb's own stderr is reported, not swallowed.
        self.assertIn("device offline", r.stdout)
        # A failing `adb root` is a warning; the poll decides the outcome.
        self.assertIn("::warning::", r.stdout)

    def assert_never_succeeds(self, mode):
        self.set("mode", mode)
        r = self.run_script(wait="2")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("::error::", r.stdout)
        self.assertGreater(self.polls(), 2)

    def test_exit_0_with_output_0_keeps_polling(self):
        # Success needs adb exit 0 AND the value 1, so this is not success.
        self.assert_never_succeeds("ok_prints0")

    def test_exit_0_with_empty_output_keeps_polling(self):
        self.assert_never_succeeds("ok_empty")

    def test_nonzero_exit_printing_1_keeps_polling(self):
        # Success needs adb exit 0 AND the value 1, so this is not success.
        self.assert_never_succeeds("rc1_prints1")

    def test_adb_missing_fails_fast(self):
        env = self.env(with_stub=False)
        env["PATH"] = os.path.dirname(BASH)
        r = self.run_script(wait="30", env=env)
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("::error::", r.stdout)

    def test_missing_argument_is_usage_error(self):
        r = subprocess.run([BASH, SCRIPT], capture_output=True, text=True)
        self.assertEqual(r.returncode, 2)


if __name__ == "__main__":
    unittest.main()
