#!/usr/bin/env python3
"""Makes sure no error dialog covers the emulator's screen during the tests.

Usage: android_clear_error_dialogs.py EMU_ID

An emulator that is slow to start can open "<app> isn't responding" during the
boot: android-emulator-runner presses a key as soon as the boot is done, and
Android blames the app in front when no window takes that key for 5 seconds.
The dialog then keeps the focus for the whole job. Android leaves the windows
behind it out of its accessibility list, and Patrol only finds native views in
that list.

The script turns error dialogs off, closes one that is already open, and waits
until a window of an activity has the focus. Before the tests that is the
launcher.

With the dialogs off, Android kills an app that hangs instead of asking the
user. A hang of the app under test still fails the test: Android ends its test
run when it doesn't take input, with or without this setting, and kills it for
any other hang. (ActivityManagerService.inputDispatchingTimedOut and
AppErrors.handleShowAnrUi, Android 13 and 15.)

It prints one line, also when it fails:

  OIDC_E2E_EVENT {"schema": "oidc.e2e_event/1", "type": "android_focus", ...}

  ready                 whether the tests can start
  focused_window        the first window seen with the focus, null for none
  error_dialogs         the titles of all error dialogs seen
  focused_window_after  the window with the focus at the end
  last_anr              Android's note of the last app that hung since the boot,
                        null for none. It also names an app that was killed
                        before its dialog opened.
  wait_ms               how long it took
  read_error            only if the last look at the screen failed: why

Exit codes: 0 when the tests can start, 1 when they can't within 60 seconds (an
::error:: line names the window), 64 for bad arguments.
"""

from __future__ import annotations

import json
import re
import subprocess
import sys
import tempfile
import time
from collections.abc import Callable

LIMIT_SECONDS = 60
INTERVAL_SECONDS = 1
ADB_SECONDS = 20

# The window titles of AppNotRespondingDialog, AppErrorDialog and their base
# class BaseErrorDialog.
DIALOG_TITLES = (
    "Application Not Responding: ",
    "Application Error: ",
    "Error Dialog",
)

# How Android prints a window: Window{1a2b3c4 u0 <title>}, with " EXITING"
# after the title while the window is closing.
_WINDOW = r"Window\{[0-9a-f]+ u-?\d+ (?P<title>.*?)(?P<exiting> EXITING)?\}"


class ReadError(Exception):
    """adb failed, or Android printed something unexpected."""


Shell = Callable[..., str]


def adb_shell(emu_id: str) -> Shell:
    def shell(*command: str) -> str:
        what = "adb shell " + " ".join(command)
        # Files, not pipes: a child of adb that outlives the timeout would keep
        # a pipe open.
        with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
            try:
                status = subprocess.run(
                    ["adb", "-s", emu_id, "shell", *command],
                    stdin=subprocess.DEVNULL,
                    stdout=out,
                    stderr=err,
                    timeout=ADB_SECONDS,
                    check=False,
                ).returncode
            except subprocess.TimeoutExpired:
                raise ReadError(f"{what} took over {ADB_SECONDS} s") from None
            out.seek(0)
            err.seek(0)
            if status != 0:
                reason = " ".join(err.read().decode(errors="replace").split())
                raise ReadError(f"{what} exited {status}: {reason}")
            return out.read().decode(errors="replace").replace("\r", "")

    return shell


def focused_window(displays: str) -> str | None:
    """The title of the main display's focused window, from
    `dumpsys window displays`. None when no window has the focus."""
    display = re.search(
        r"^ *Display: mDisplayId=0\b(.*?)(?=^ *Display: mDisplayId=|\Z)",
        displays,
        re.S | re.M,
    )
    focus = display and re.search(r"^ *mCurrentFocus=(.*)$", display[1], re.M)
    if not focus:
        raise ReadError("dumpsys window displays has no focus for display 0")
    if focus[1].strip() == "null":
        return None
    window = re.fullmatch(_WINDOW, focus[1].strip())
    if not window:
        raise ReadError(f"unknown focus in dumpsys window displays: {focus[1]}")
    return window["title"]


def error_dialogs(windows: str) -> list[str]:
    """The titles of the open error dialogs, from `dumpsys window windows`."""
    found = list(re.finditer(rf"^ *Window #\d+ {_WINDOW}:$", windows, re.M))
    if not found:
        raise ReadError("dumpsys window windows has no window")
    return [
        w["title"]
        for w in found
        if not w["exiting"] and w["title"].startswith(DIALOG_TITLES)
    ]


def last_anr(text: str) -> str | None:
    """When, where and why an app last hung, from `dumpsys window lastanr`."""
    if "<no ANR has occurred since boot>" in text:
        return None
    # The first lines. Pages about every window follow.
    lines = re.findall(
        r"^  ((?:ANR time|Application at fault|Window at fault|Reason): .*)$",
        text,
        re.M,
    )
    if not lines:
        raise ReadError("dumpsys window lastanr has an unknown format")
    return "; ".join(lines)


def clear(
    shell: Shell,
    clock: Callable[[], float] = time.monotonic,
    sleep: Callable[[float], None] = time.sleep,
) -> dict:
    """Clears the screen and returns the record of what it saw."""
    shell("settings", "put", "global", "hide_error_dialogs", "1")
    setting = shell("settings", "get", "global", "hide_error_dialogs").strip()
    if setting != "1":
        raise ReadError(f"hide_error_dialogs is {setting!r} after setting it to 1")

    start = clock()
    looks: list[str | None] = []
    dialogs_seen: list[str] = []
    while True:
        ready = False
        error = None
        try:
            focused = focused_window(shell("dumpsys", "window", "displays"))
            dialogs = error_dialogs(shell("dumpsys", "window", "windows"))
            looks.append(focused)
            dialogs_seen += [d for d in dialogs if d not in dialogs_seen]
            if dialogs:
                shell(
                    "am",
                    "broadcast",
                    "-a",
                    "android.intent.action.CLOSE_SYSTEM_DIALOGS",
                )
            # Only an activity's window has a component name, "package/class",
            # as its title. The lock screen, for example, is NotificationShade.
            ready = not dialogs and focused is not None and "/" in focused
        except ReadError as e:
            error = str(e)
        waited = clock() - start
        if ready or waited >= LIMIT_SECONDS:
            break
        sleep(INTERVAL_SECONDS)

    try:
        anr = last_anr(shell("dumpsys", "window", "lastanr"))
    except ReadError as e:
        anr = f"unreadable: {e}"
    return {
        "schema": "oidc.e2e_event/1",
        "type": "android_focus",
        "ready": ready,
        "focused_window": looks[0] if looks else None,
        "error_dialogs": dialogs_seen,
        "focused_window_after": looks[-1] if looks else None,
        "last_anr": anr,
        "wait_ms": round(waited * 1000),
        **({"read_error": error} if error else {}),
    }


def main(argv: list[str]) -> int:
    if len(argv) != 1 or not argv[0]:
        print("usage: android_clear_error_dialogs.py EMU_ID", file=sys.stderr)
        return 64
    title = "::error title=android-screen-not-ready::"
    try:
        record = clear(adb_shell(argv[0]))
    except ReadError as e:
        print(f"{title}could not turn error dialogs off on {argv[0]}: {e}")
        return 1
    print(f"OIDC_E2E_EVENT {json.dumps(record)}")
    if record["ready"]:
        return 0
    if "read_error" in record:
        problem = f"its windows can't be read: {record['read_error']}"
    else:
        window = record["focused_window_after"] or "no window"
        problem = f"{window} has the focus, not an app's window"
    seen = ", ".join(record["error_dialogs"]) or "none"
    print(
        f"{title}after {LIMIT_SECONDS} s {argv[0]} isn't ready for the tests: "
        f"{problem}. Error dialogs seen: {seen}"
    )
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
