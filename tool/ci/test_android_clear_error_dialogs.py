"""Self-test for tool/ci/android_clear_error_dialogs.py.

Run from the repository root:
  python3 -m unittest tool/ci/test_android_clear_error_dialogs.py

A fake device answers the shell commands in the format Android 13 and 15 print
(DisplayContent.dump, RootWindowContainer.dumpWindowsNoHeader and
WindowManagerService.saveANRStateLocked). Its clock only moves when the script
sleeps, so no test waits.
"""

from __future__ import annotations

import contextlib
import io
import json
import os
import subprocess
import sys
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(__file__))

import android_clear_error_dialogs as script  # noqa: E402

LAUNCHER = (
    "com.google.android.apps.nexuslauncher/"
    "com.google.android.apps.nexuslauncher.NexusLauncherActivity"
)
ANR = "Application Not Responding: com.google.android.apps.nexuslauncher"
NO_ANR = (
    "WINDOW MANAGER LAST ANR (dumpsys window lastanr)\n"
    "  <no ANR has occurred since boot>\n"
)
SOME_ANR = f"""WINDOW MANAGER LAST ANR (dumpsys window lastanr)
  ANR time: Dec 29, 2026, 5:59:37 PM
  Application at fault: {LAUNCHER}
  Reason: Application does not have a focused window

  Display #0 currentFocus=null focusedApp=ActivityRecord{{1 u0 {LAUNCHER} t2}}
  Window #0 Window{{abc u0 {LAUNCHER}}}:
"""


def window(title: str | None) -> str:
    return "null" if title is None else f"Window{{4ec5fb5 u0 {title}}}"


def displays(focus: str, other: str = "null") -> str:
    return (
        "WINDOW MANAGER DISPLAY CONTENTS (dumpsys window displays)\n"
        "  Display: mDisplayId=2\n"
        f"  mCurrentFocus={other}\n"
        "  Display: mDisplayId=0 (organized)\n"
        "    init=320x640 160dpi cur=320x640 app=320x616\n"
        f"  mCurrentFocus={focus}\n"
        "  mFocusedApp=ActivityRecord{ab u0 com.example/.Main t7}\n"
    )


def windows(titles: list[str]) -> str:
    return "WINDOW MANAGER WINDOWS (dumpsys window windows)\n" + "".join(
        f"  Window #{i} Window{{4ec5fb5 u0 {t}}}:\n    mDisplayId=0\n"
        for i, t in enumerate(titles)
    )


class Device:
    """Each look at the screen takes the next (focus, dialogs) of [screens];
    the last one stays. A dialog in [closes] goes away when it is told to."""

    def __init__(self, *screens, closes=True, anr=NO_ANR, setting="1") -> None:
        self.screens = list(screens)
        self.closes = closes
        self.anr = anr
        self.setting = setting
        self.calls: list[str] = []
        self.now = 0.0

    def shell(self, *command: str) -> str:
        call = " ".join(command)
        self.calls.append(call)
        screen = self.screens[0]
        if call == "settings put global hide_error_dialogs 1":
            return ""
        if call == "settings get global hide_error_dialogs":
            return f"{self.setting}\n"
        if call == "dumpsys window displays":
            if isinstance(screen, Exception):
                raise screen
            return displays(window(screen[0]))
        if call == "dumpsys window windows":
            return windows(["StatusBar", *screen[1], LAUNCHER])
        if call == "am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS":
            return "Broadcast completed: result=0\n"
        if call == "dumpsys window lastanr":
            return self.anr
        raise AssertionError(f"unexpected command: {call}")

    def sleep(self, seconds: float) -> None:
        self.now += seconds
        broadcasts = sum(c.startswith("am broadcast") for c in self.calls)
        shows_dialog = not isinstance(self.screens[0], Exception) and self.screens[0][1]
        if len(self.screens) > 1 and not (
            shows_dialog and not (self.closes and broadcasts)
        ):
            self.screens.pop(0)

    def clear(self) -> dict:
        return script.clear(self.shell, clock=lambda: self.now, sleep=self.sleep)

    def broadcasts(self) -> int:
        return sum(c.startswith("am broadcast") for c in self.calls)


class ClearTest(unittest.TestCase):
    def test_launcher_in_front_is_ready_at_once(self) -> None:
        device = Device((LAUNCHER, []))
        self.assertEqual(
            device.clear(),
            {
                "schema": "oidc.e2e_event/1",
                "type": "android_focus",
                "ready": True,
                "focused_window": LAUNCHER,
                "error_dialogs": [],
                "focused_window_after": LAUNCHER,
                "last_anr": None,
                "wait_ms": 0,
            },
        )
        self.assertEqual(device.broadcasts(), 0)

    def test_dialogs_are_off_before_the_first_look(self) -> None:
        # Otherwise one could open right after the look.
        device = Device((LAUNCHER, []))
        device.clear()
        self.assertEqual(
            device.calls[0], "settings put global hide_error_dialogs 1"
        )

    def test_open_dialog_is_closed_and_recorded(self) -> None:
        device = Device((ANR, [ANR]), (None, []), (LAUNCHER, []), anr=SOME_ANR)
        record = device.clear()
        self.assertTrue(record["ready"])
        self.assertEqual(record["focused_window"], ANR)
        self.assertEqual(record["error_dialogs"], [ANR])
        self.assertEqual(record["focused_window_after"], LAUNCHER)
        self.assertEqual(record["wait_ms"], 2000)
        self.assertEqual(
            record["last_anr"],
            f"ANR time: Dec 29, 2026, 5:59:37 PM; Application at fault: {LAUNCHER}; "
            "Reason: Application does not have a focused window",
        )
        self.assertEqual(device.broadcasts(), 1)

    def test_dialog_behind_a_focused_app_is_closed_too(self) -> None:
        crash = "Application Error: com.android.chrome"
        device = Device((LAUNCHER, [crash]), (LAUNCHER, []))
        record = device.clear()
        self.assertTrue(record["ready"])
        self.assertEqual(record["error_dialogs"], [crash])
        self.assertEqual(device.broadcasts(), 1)
        # Ready only once a second look shows that the dialog is gone.
        self.assertEqual(record["wait_ms"], 1000)

    def test_dialog_that_opens_late_is_closed_too(self) -> None:
        device = Device((None, []), (ANR, [ANR]), (LAUNCHER, []))
        record = device.clear()
        self.assertTrue(record["ready"])
        self.assertIsNone(record["focused_window"])
        self.assertEqual(record["error_dialogs"], [ANR])

    def test_dialog_that_stays_is_not_ready(self) -> None:
        device = Device((ANR, [ANR]), closes=False)
        record = device.clear()
        self.assertFalse(record["ready"])
        self.assertEqual(record["focused_window_after"], ANR)
        self.assertEqual(record["wait_ms"], 60000)

    def test_no_focus_is_not_ready(self) -> None:
        record = Device((None, [])).clear()
        self.assertFalse(record["ready"])
        self.assertIsNone(record["focused_window_after"])

    def test_lock_screen_is_not_ready(self) -> None:
        record = Device(("NotificationShade", [])).clear()
        self.assertFalse(record["ready"])
        self.assertEqual(record["focused_window_after"], "NotificationShade")

    def test_a_failed_look_is_repeated(self) -> None:
        offline = script.ReadError("adb shell exited 1: device offline")
        record = Device(offline, (LAUNCHER, [])).clear()
        self.assertTrue(record["ready"])
        self.assertNotIn("read_error", record)

    def test_looks_that_all_fail_are_not_ready(self) -> None:
        offline = script.ReadError("adb shell exited 1: device offline")
        record = Device(offline).clear()
        self.assertFalse(record["ready"])
        self.assertEqual(
            record["read_error"], "adb shell exited 1: device offline"
        )

    def test_setting_that_does_not_stick_is_not_ready(self) -> None:
        record = Device((LAUNCHER, []), setting="null").clear()
        self.assertFalse(record["ready"])
        self.assertEqual(
            record["read_error"],
            "hide_error_dialogs is 'null' after setting it to 1",
        )

    def test_a_failed_setting_is_repeated(self) -> None:
        device = Device((None, []), (None, []), (LAUNCHER, []))
        puts = []

        def shell(*command: str) -> str:
            if command[:2] == ("settings", "put"):
                puts.append(device.now)
                if len(puts) == 1:
                    raise script.ReadError("adb shell exited 1: device offline")
            return device.shell(*command)

        record = script.clear(shell, clock=lambda: device.now, sleep=device.sleep)
        self.assertTrue(record["ready"])
        # Not a third time: once it is set, it stays.
        self.assertEqual(puts, [0.0, 1.0])


class ParseTest(unittest.TestCase):
    def test_only_the_main_display_counts(self) -> None:
        text = displays(window(None), other=window(LAUNCHER))
        self.assertIsNone(script.focused_window(text))

    def test_android_13_format(self) -> None:
        text = displays(window(LAUNCHER)).replace("(organized)", "rootTasks=2")
        self.assertEqual(script.focused_window(text), LAUNCHER)

    def test_closing_window(self) -> None:
        self.assertEqual(
            script.focused_window(displays(window(f"{ANR} EXITING"))), ANR
        )
        self.assertEqual(
            script.error_dialogs(windows([f"{ANR} EXITING", LAUNCHER])), []
        )

    def test_every_error_dialog_is_found(self) -> None:
        titles = [ANR, "Application Error: com.a", "Error Dialog"]
        self.assertEqual(
            script.error_dialogs(windows(["StatusBar", *titles, LAUNCHER])), titles
        )

    def test_unknown_output_is_an_error(self) -> None:
        # Nothing found in output of another format must not pass for "no
        # dialog" or "no hang".
        for read in (script.focused_window, script.error_dialogs, script.last_anr):
            for text in ("", "Can't find service: window\n"):
                with self.subTest(read=read.__name__, text=text):
                    with self.assertRaises(script.ReadError):
                        read(text)
        with self.assertRaises(script.ReadError):
            script.focused_window(displays("something else"))


class AdbShellTest(unittest.TestCase):
    def run_with(self, run):
        with mock.patch.object(subprocess, "run", run):
            return script.adb_shell("emulator-5554")("dumpsys", "window")

    def test_returns_the_output_without_carriage_returns(self) -> None:
        def run(command, stdout, timeout, **_):
            self.assertEqual(
                command, ["adb", "-s", "emulator-5554", "shell", "dumpsys", "window"]
            )
            self.assertEqual(timeout, 20)
            stdout.write(b"one\r\ntwo\n")
            return subprocess.CompletedProcess(command, 0)

        self.assertEqual(self.run_with(run), "one\ntwo\n")

    def test_failure_names_the_command_and_the_reason(self) -> None:
        def run(command, stderr, **_):
            stderr.write(b"error: device\noffline\n")
            return subprocess.CompletedProcess(command, 1)

        with self.assertRaisesRegex(
            script.ReadError,
            "^adb shell dumpsys window exited 1: error: device offline$",
        ):
            self.run_with(run)

    def test_hung_adb_is_a_failure(self) -> None:
        def run(command, timeout, **_):
            raise subprocess.TimeoutExpired(command, timeout)

        with self.assertRaisesRegex(script.ReadError, "took over 20 s"):
            self.run_with(run)


class MainTest(unittest.TestCase):
    def main(self, device: Device) -> tuple[int, list[str]]:
        out = io.StringIO()
        with (
            mock.patch.object(script, "adb_shell", lambda _: device.shell),
            mock.patch.object(
                script.clear,
                "__defaults__",
                (lambda: device.now, device.sleep),
            ),
            contextlib.redirect_stdout(out),
        ):
            code = script.main(["emulator-5554"])
        return code, out.getvalue().splitlines()

    def test_ready_prints_only_the_record(self) -> None:
        code, lines = self.main(Device((LAUNCHER, [])))
        self.assertEqual(code, 0)
        self.assertEqual(len(lines), 1)
        marker, _, record = lines[0].partition(" ")
        self.assertEqual(marker, "OIDC_E2E_EVENT")
        self.assertTrue(json.loads(record)["ready"])

    def test_failure_prints_the_record_and_names_the_window(self) -> None:
        for device, problem in (
            (Device((ANR, [ANR]), closes=False), f"{ANR} has the focus"),
            (Device((None, [])), "no window has the focus"),
            (
                Device(script.ReadError("device offline")),
                "device offline",
            ),
            (Device((LAUNCHER, []), setting="null"), "hide_error_dialogs is 'null'"),
        ):
            with self.subTest(problem=problem):
                code, lines = self.main(device)
                self.assertEqual(code, 1)
                self.assertFalse(json.loads(lines[0].partition(" ")[2])["ready"])
                self.assertEqual(len(lines), 2)
                self.assertTrue(lines[1].startswith("::error "))
                self.assertIn(problem, lines[1])

    def test_missing_argument_is_a_usage_error(self) -> None:
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(script.main([]), 64)


if __name__ == "__main__":
    unittest.main()
