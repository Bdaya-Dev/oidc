"""Self-test for android_patrol_watchdog.sh, run against a fake `adb`.

Run: python3 -m unittest tool/ci/test_android_patrol_watchdog.py
"""

import json
import os
import shutil
import subprocess
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "android_patrol_watchdog.sh")
BASH = shutil.which("bash")

ADB = r"""#!/usr/bin/env bash
# Fake adb. A probe named in $FAKE_ADB_STATE/hung never answers.
state="$FAKE_ADB_STATE"
echo "$*" >> "$state/calls.txt"
if [ "$1" = "-s" ]; then shift 2; fi
if [ -f "$state/hung" ] && [ "$*" = "$(cat "$state/hung")" ]; then
  exec sleep 30
fi
case "$1" in
  pull) echo "trace" > "$3/anr_1" ;;
  *) echo "fake: $*" ;;
esac
"""

# adb's own command line is safe to record; anything else can carry a token.
PS = r"""#!/usr/bin/env bash
case "$*" in
  *args*) printf '%s\n' '10 adb adb -s emulator-5554 install app.apk' \
    '11 java java -Pdart-defines=SECRET_TOKEN' ;;
  *) printf '%s\n' '10 1 5 S adb' '11 1 5 S java' ;;
esac
"""


class AndroidPatrolWatchdogTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.state = self.path("state")
        self.bin = self.path("bin")
        self.out = self.path("diag")
        os.mkdir(self.state)
        os.mkdir(self.bin)
        for name, body in (("adb", ADB), ("ps", PS), ("jps", "#!/bin/sh\n")):
            stub = os.path.join(self.bin, name)
            with open(stub, "w", newline="\n") as f:
                f.write(body)
            os.chmod(stub, 0o755)

    def path(self, name):
        return os.path.join(self.tmp.name, name).replace(os.sep, "/")

    def hang(self, probe):
        with open(os.path.join(self.state, "hung"), "w", newline="\n") as f:
            f.write(probe + "\n")

    def run_script(self, command, limit="30"):
        env = dict(os.environ)
        env["FAKE_ADB_STATE"] = self.state
        env["PATH"] = self.bin + os.pathsep + env["PATH"]
        env["WATCHDOG_SECONDS"] = limit
        env["WATCHDOG_ADB_SECONDS"] = "2"
        return subprocess.run(
            [BASH, SCRIPT, "emulator-5554", self.out, "--", BASH, "-c", command],
            env=env, capture_output=True, text=True, timeout=90,
        )

    def calls(self):
        path = os.path.join(self.state, "calls.txt")
        if not os.path.exists(path):
            return ""
        with open(path) as f:
            return f.read()

    def event(self, result):
        marker = "OIDC_E2E_EVENT "
        lines = [x for x in result.stdout.splitlines() if x.startswith(marker)]
        self.assertEqual(len(lines), 1, result.stdout)
        return json.loads(lines[0][len(marker):])

    def read(self, name):
        with open(os.path.join(self.out, name)) as f:
            return f.read()

    def test_a_command_that_ends_keeps_its_status_and_output(self):
        r = self.run_script("echo ran; exit 3")
        self.assertEqual(r.returncode, 3, r.stdout + r.stderr)
        self.assertIn("ran", r.stdout)
        self.assertNotIn("OIDC_E2E_EVENT", r.stdout)
        self.assertEqual(self.calls(), "")

    def test_a_hung_command_is_named_recorded_and_killed(self):
        pid_file = self.path("child.pid")
        # The child outlives the test unless it is killed, and keeps no pipe
        # open, so a survivor shows as a live PID however slow the probes are.
        r = self.run_script(
            f"sleep 600 > /dev/null 2>&1 & echo $! > '{pid_file}'; wait",
            limit="2")
        self.assertEqual(r.returncode, 124, r.stdout + r.stderr)
        self.assertIn("::error title=android-test-hang::", r.stdout)
        self.assertEqual(self.event(r), {
            "schema": "oidc.e2e_event/1", "type": "android_test_hang",
            "limit_seconds": 2, "guest_shell": "ok",
            "package_service": "ok", "service_manager": "ok"})
        self.assertIn("fake: devices -l", self.read("adb-devices.txt"))
        self.assertIn("fake: shell service list", self.read("service-list.txt"))
        self.assertIn("fake: shell pm list packages", self.read("pm-packages.txt"))
        self.assertIn("fake: shell ps -A", self.read("guest-ps.txt"))
        self.assertIn("dumpsys activity processes",
                      self.read("dumpsys-activity.txt"))
        self.assertIn("trace", self.read("anr/anr_1"))
        with open(pid_file) as f:
            child = int(f.read())
        deadline = time.monotonic() + 10
        while self.alive(child) and time.monotonic() < deadline:
            time.sleep(0.2)
        survived = self.alive(child)
        if survived:
            subprocess.run([BASH, "-c", f"kill -KILL {child}"], timeout=30)
        self.assertFalse(survived, "a child of the command survived")

    def alive(self, pid):
        """Whether the shell's process [pid] still runs. A zombie does not."""
        probe = subprocess.run([BASH, "-c", f"kill -0 {pid}"],
                               capture_output=True, timeout=30)
        if probe.returncode != 0:
            return False
        try:
            with open(f"/proc/{pid}/stat") as f:
                return f.read().rsplit(")", 1)[1].split()[0] != "Z"
        except OSError:
            return True

    def test_an_unanswered_probe_is_bounded_and_reported(self):
        self.hang("shell pm list packages")
        r = self.run_script("sleep 30", limit="2")
        self.assertEqual(r.returncode, 124, r.stdout + r.stderr)
        event = self.event(r)
        self.assertEqual(event["package_service"], "unanswered")
        self.assertEqual(event["guest_shell"], "ok")

    def test_only_adb_command_lines_are_recorded(self):
        self.run_script("sleep 30", limit="2")
        self.assertIn("install app.apk", self.read("host-adb.txt"))
        self.assertIn("11 1 5 S java", self.read("host-processes.txt"))
        for root, _, files in os.walk(self.out):
            for name in files:
                with open(os.path.join(root, name)) as f:
                    self.assertNotIn("SECRET_TOKEN", f.read(), name)

    def test_usage(self):
        r = subprocess.run([BASH, SCRIPT, "emulator-5554"],
                           capture_output=True, text=True, timeout=30)
        self.assertEqual(r.returncode, 2)


if __name__ == "__main__":
    unittest.main()
