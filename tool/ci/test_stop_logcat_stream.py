"""Self-test for stop_logcat_stream.sh.

Run: python3 -m unittest tool/ci/test_stop_logcat_stream.py

Needs pkill and pgrep (procps), so it is skipped where they are missing. A fake
`adb` that sleeps stands in for the logcat stream: its command line matches the
real stream's, `adb -s emulator-5554 logcat -v threadtime`.
"""

import os
import shutil
import signal
import subprocess
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "stop_logcat_stream.sh")
BASH = shutil.which("bash")
HAVE_PROCPS = shutil.which("pkill") is not None and shutil.which("pgrep") is not None

SLEEPING_ADB = """#!/usr/bin/env bash
exec -a "adb $*" sleep 300
"""

FAILING_PKILL = """#!/usr/bin/env bash
echo "pkill: boom" >&2
exit 2
"""


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    # A zombie still answers kill 0; read its state.
    try:
        with open(f"/proc/{pid}/stat") as f:
            return f.read().rsplit(")", 1)[1].split()[0] != "Z"
    except OSError:
        return False


@unittest.skipUnless(HAVE_PROCPS, "needs pkill and pgrep")
class StopLogcatStreamTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.bin = os.path.join(self.tmp.name, "bin")
        os.mkdir(self.bin)
        self.procs = []
        self.addCleanup(self.reap)

    def reap(self):
        for p in self.procs:
            if p.poll() is None:
                p.kill()
            p.wait()

    def write_bin(self, name, body):
        path = os.path.join(self.bin, name)
        with open(path, "w", newline="\n") as f:
            f.write(body)
        os.chmod(path, 0o755)

    def start_stream(self, serial="emulator-5554", extra=()):
        self.write_bin("adb", SLEEPING_ADB)
        env = dict(os.environ, PATH=self.bin + os.pathsep + os.environ["PATH"])
        p = subprocess.Popen(
            ["adb", "-s", serial, "logcat", "-v", "threadtime", *extra],
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        self.procs.append(p)
        time.sleep(0.3)
        return p

    def run_script(self, env_extra=None):
        env = dict(os.environ)
        if env_extra:
            env.update(env_extra)
        return subprocess.run(
            [BASH, SCRIPT], env=env, capture_output=True, text=True, timeout=60
        )

    def test_stops_a_running_stream(self):
        p = self.start_stream()
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        p.wait(timeout=5)
        self.assertFalse(alive(p.pid))
        self.assertIn("stopped", r.stdout)

    def test_nothing_running_is_reported_and_succeeds(self):
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("no logcat stream", r.stdout)

    def test_leaves_other_adb_commands_alone(self):
        self.write_bin("adb", SLEEPING_ADB)
        env = dict(os.environ, PATH=self.bin + os.pathsep + os.environ["PATH"])
        bystander = subprocess.Popen(
            ["adb", "-s", "emulator-5554", "shell", "getprop"],
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        self.procs.append(bystander)
        time.sleep(0.3)
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIsNone(bystander.poll())

    def test_pkill_error_is_a_failure(self):
        self.write_bin("pkill", FAILING_PKILL)
        r = self.run_script({"PATH": self.bin + os.pathsep + os.environ["PATH"]})
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("::error::", r.stdout)


if __name__ == "__main__":
    unittest.main()
