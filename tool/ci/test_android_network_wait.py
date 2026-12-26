"""Self-test for android_network_wait.sh, run against a fake `adb`.

Run: python3 -m unittest tool/ci/test_android_network_wait.py

testdata/dumpsys_connectivity_no_internet.txt carries the capabilities the
emulator reported in run 51846267034 (android basic-35), where it had no
internet for the whole job. That run captured logcat and not `dumpsys`, so the
lines around the capabilities follow dumpsys's format and are not a capture.
"""

import json
import os
import shutil
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "android_network_wait.sh")
BASH = shutil.which("bash")
with open(os.path.join(HERE, "testdata", "dumpsys_connectivity_no_internet.txt")) as f:
    NO_INTERNET = f.read()
VALIDATED = NO_INTERNET.replace("&TRUSTED&", "&TRUSTED&VALIDATED&")

STUB = r"""#!/usr/bin/env bash
# Fake adb. State lives in $FAKE_ADB_STATE.
state="$FAKE_ADB_STATE"
echo "$*" >> "$state/calls.txt"
if [ "$1" = "-s" ]; then shift 2; fi
case "$*" in
  "shell dumpsys connectivity")
    n=$(( $(cat "$state/polls") + 1 ))
    echo "$n" > "$state/polls"
    if [ -f "$state/toggled" ] && [ -f "$state/toggle_fixes" ]; then
      cat "$state/good"
    elif [ "$n" -le "$(cat "$state/bad_polls")" ]; then
      cat "$state/bad"
    else
      cat "$state/good"
    fi
    ;;
  "shell ip route show table all") echo "fake-route" ;;
  "shell getprop") printf '[net.dns1]: [10.0.2.3]\n[ro.other]: [x]\n' ;;
  "shell svc wifi disable") ;;
  "shell svc wifi enable") : > "$state/toggled" ;;
  "logcat -d -v threadtime")
    printf '%s\n' 'I resolv  : res_nsend: used send_dg 0 terrno: 101' \
      'V WifiPickerTracker: [AndroidWifi][Connected / No internet access]' \
      'I other   : unrelated'
    ;;
  *) exit 3 ;;
esac
"""


class AndroidNetworkWaitTest(unittest.TestCase):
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
        self.set("bad_polls", "0")
        self.set("bad", NO_INTERNET)
        self.set("good", VALIDATED)
        self.logcat = os.path.join(self.tmp.name, "dump.txt").replace(os.sep, "/")

    def set(self, name, value):
        with open(os.path.join(self.state, name), "w", newline="\n") as f:
            f.write(value + "\n")

    def polls(self):
        with open(os.path.join(self.state, "polls")) as f:
            return int(f.read())

    def run_script(self, wait="30"):
        env = dict(os.environ)
        env["FAKE_ADB_STATE"] = self.state
        env["PATH"] = self.bin + os.pathsep + env["PATH"]
        env["NETWORK_WAIT_SECONDS"] = wait
        env["NETWORK_WAIT_INTERVAL"] = "0.1"
        env["NETWORK_WAIT_LOGCAT"] = self.logcat
        return subprocess.run(
            [BASH, SCRIPT, "emulator-5554"],
            env=env, capture_output=True, text=True, timeout=60,
        )

    def assert_times_out(self, dumpsys):
        self.set("bad_polls", "100000")
        self.set("bad", dumpsys)
        r = self.run_script(wait="2")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("::error title=android-network-not-validated::", r.stdout)
        return r

    def test_validated_at_once(self):
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.polls(), 1)

    def test_validated_after_a_few_polls(self):
        self.set("bad_polls", "3")
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.polls(), 4)

    def test_no_internet_times_out_and_dumps_the_network_state(self):
        r = self.assert_times_out(NO_INTERNET)
        self.assertIn("fake-route", r.stdout)
        self.assertIn("[net.dns1]", r.stdout)
        self.assertNotIn("ro.other", r.stdout)
        self.assertIn("NetworkAgentInfo{network{100}", r.stdout)

    def events(self, result):
        marker = "OIDC_E2E_EVENT "
        return [json.loads(x[len(marker):])
                for x in result.stdout.splitlines() if x.startswith(marker)]

    def calls(self):
        with open(os.path.join(self.state, "calls.txt")) as f:
            return f.read()

    def test_a_validated_network_is_left_alone(self):
        r = self.run_script()
        self.assertNotIn("svc wifi", self.calls())
        self.assertEqual(self.events(r), [])

    def test_a_wifi_reset_that_works_passes_and_is_counted(self):
        self.set("bad_polls", "100000")
        self.set("toggle_fixes", "1")
        r = self.run_script(wait="2")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.events(r), [{
            "schema": "oidc.e2e_event/1", "type": "network_recovery",
            "network_recovery": "ok", "method": "svc_wifi_toggle"}])
        self.assertIn("::warning title=android-network-recovered::", r.stdout)
        # The broken state is captured before the reset destroys it.
        self.assertLess(r.stdout.index("fake-route"),
                        r.stdout.index("resetting wifi"))
        self.assertTrue(os.path.exists(self.logcat))
        calls = self.calls()
        self.assertLess(calls.index("logcat -d"), calls.index("svc wifi disable"))
        self.assertLess(calls.index("svc wifi disable"),
                        calls.index("svc wifi enable"))

    def test_a_wifi_reset_that_fails_is_counted_and_tried_once(self):
        r = self.assert_times_out(NO_INTERNET)
        self.assertEqual([e["network_recovery"] for e in self.events(r)],
                         ["failed"])
        self.assertEqual(self.calls().count("svc wifi enable"), 1)

    def test_a_timeout_keeps_the_logcat(self):
        r = self.assert_times_out(NO_INTERNET)
        with open(self.logcat) as f:
            self.assertIn("unrelated", f.read())
        self.assertIn("terrno: 101", r.stdout)
        self.assertIn("No internet access", r.stdout)
        self.assertNotIn("unrelated", r.stdout)

    def test_another_validated_network_does_not_count(self):
        other = VALIDATED.split("\n")[2].replace("network{100}", "network{101}")
        self.assert_times_out(NO_INTERNET + other)

    def test_a_capability_merely_containing_the_word_does_not_count(self):
        self.assert_times_out(
            NO_INTERNET.replace("&TRUSTED&", "&TRUSTED&PARTIAL_VALIDATED&"))

    def test_no_default_network(self):
        self.assert_times_out("Active default network: none")


if __name__ == "__main__":
    unittest.main()
