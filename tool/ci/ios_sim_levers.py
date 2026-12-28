#!/usr/bin/env python3
"""Applies and verifies the iOS simulator load levers for the E2E job.

Two settings inside the simulator, measured to cut host load on the 3-vCPU
macOS runners (run 51738112729):

  apsd off      The simulator's push daemon has no push courier to reach in
                CI and logs its reconnect loop at ~1,800 lines a second, which
                keeps diagnosticd busy.
  Reduce Motion UIKit replaces its slide and zoom animations with fades, so
                the simulator renders far fewer animation frames.

apsd goes off in every leg. Reduce Motion only where `apply` is given
`--reduce-motion` (the heavy leg): the light leg's lifecycle scenarios exist
to exercise the real sheet present and dismiss timing (#503, #518).

`apply` sets the leg's levers and checks the observed set matches the
expected one: `launchctl print` must report apsd as not loaded (exit 113),
and ReduceMotionEnabled must read back as 1 where expected and not as 1
elsewhere. Where it turns Reduce Motion on, the change notification must
post as well. `verify` repeats those reads after the tests against the set the
apply record names. Each phase writes its record into one JSON file (schema
oidc.ios_sim_levers/1) and exits 1 when a check fails, so a lever that did
not take, did not hold, or is on where it should not be fails the job.

Run:  python3 tool/ci/ios_sim_levers.py apply [--reduce-motion] --udid <udid> --out <json>
      python3 tool/ci/ios_sim_levers.py verify --udid <udid> --out <json>
"""

import argparse
import json
import pathlib
import subprocess
import sys
import time

SCHEMA = "oidc.ios_sim_levers/1"
APSD = "system/com.apple.apsd"
# launchctl's exit status for "Could not find service".
NOT_LOADED = 113
MOTION = ("com.apple.Accessibility", "ReduceMotionEnabled")
MOTION_NOTIFY = "com.apple.accessibility.reduce.motion.status"
# `defaults read` of a key that was never written.
MOTION_UNSET = "does not exist"
# Per simctl call. On the loaded CI hosts one call has taken about 10 s
# (run 51768970236: the light leg's apply step took 59 s for its five calls),
# so this leaves room for a slow call while still ending a hung one.
TIMEOUT_S = 180


def run_command(args, timeout=TIMEOUT_S):
    """Runs a command; returns (exit status, stdout and stderr together).

    A call that times out or cannot start returns a nonzero status and says
    why, so the step fails with a record instead of hanging or raising.
    Output that is not valid UTF-8 is kept with replacement characters.
    """
    try:
        p = subprocess.run(
            args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            encoding="utf-8", errors="replace", check=False, timeout=timeout,
        )
    except subprocess.TimeoutExpired:
        return 124, f"timed out after {timeout} s: {' '.join(args)}"
    except OSError as e:
        return 127, f"cannot run {args[0]}: {e}"
    return p.returncode, p.stdout


def _spawn(run, udid, *args):
    return run(["xcrun", "simctl", "spawn", udid, *args])


def _read_state(run, udid, expected, record, problems):
    print_rc, _ = _spawn(run, udid, "launchctl", "print", APSD)
    record["apsd"]["print_rc"] = print_rc
    if print_rc != NOT_LOADED:
        problems.append(
            f"apsd is still loaded (launchctl print exit {print_rc}, expected {NOT_LOADED})"
        )
    read_rc, out = _spawn(run, udid, "defaults", "read", *MOTION)
    value = out.strip()
    on = read_rc == 0 and value == "1"
    # Off only when the read says so: the value 0, or the key never written.
    off = (read_rc == 0 and value == "0") or (read_rc != 0 and MOTION_UNSET in value)
    record["reduce_motion"]["read_rc"] = read_rc
    record["reduce_motion"]["read"] = value
    record["reduce_motion"]["on"] = True if on else False if off else None
    if expected["reduce_motion"] and not on:
        problems.append(
            f"Reduce Motion reads back {value!r} (exit {read_rc}), expected '1'"
        )
    elif not expected["reduce_motion"] and on:
        problems.append("Reduce Motion is on, but this leg expects it off")
    elif not expected["reduce_motion"] and not off:
        problems.append(
            f"cannot read Reduce Motion: {value!r} (exit {read_rc})"
        )


def _record(phase, udid, expected):
    return {
        "schema": SCHEMA,
        "phase": phase,
        "udid": udid,
        "expected": dict(expected),
        "t": int(time.time()),
        "apsd": {},
        "reduce_motion": {},
    }


def expected_levers(reduce_motion):
    return {"apsd_off": True, "reduce_motion": bool(reduce_motion)}


def apply(udid, reduce_motion, run=run_command):
    expected = expected_levers(reduce_motion)
    record = _record("apply", udid, expected)
    problems = []
    # print exits 113 for any label launchd doesn't have, so "not loaded"
    # afterwards proves the bootout only if apsd was loaded before it.
    before_rc = _spawn(run, udid, "launchctl", "print", APSD)[0]
    record["apsd"]["print_rc_before"] = before_rc
    if before_rc != 0:
        problems.append(
            f"apsd was not loaded before the bootout (launchctl print exit {before_rc}); "
            f"is {APSD} still its label?"
        )
    # Disable first so launchd does not start apsd again on demand.
    disable_rc = _spawn(run, udid, "launchctl", "disable", APSD)[0]
    record["apsd"]["disable_rc"] = disable_rc
    if disable_rc != 0:
        problems.append(f"launchctl disable {APSD} failed (exit {disable_rc})")
    bootout_rc = _spawn(run, udid, "launchctl", "bootout", APSD)[0]
    record["apsd"]["bootout_rc"] = bootout_rc
    if before_rc == 0 and bootout_rc != 0:
        problems.append(f"launchctl bootout {APSD} failed (exit {bootout_rc})")
    if reduce_motion:
        write_rc = _spawn(run, udid, "defaults", "write", *MOTION, "-bool", "true")[0]
        record["reduce_motion"]["write_rc"] = write_rc
        if write_rc != 0:
            problems.append(f"Reduce Motion write failed (exit {write_rc})")
        notify_rc = _spawn(run, udid, "notifyutil", "-p", MOTION_NOTIFY)[0]
        record["reduce_motion"]["notify_rc"] = notify_rc
        if notify_rc != 0:
            problems.append(
                f"Reduce Motion change notification failed (exit {notify_rc})"
            )
    _read_state(run, udid, expected, record, problems)
    record["problems"] = problems
    record["ok"] = not problems
    return record


def verify(udid, expected, run=run_command):
    record = _record("end", udid, expected)
    problems = []
    _read_state(run, udid, expected, record, problems)
    record["problems"] = problems
    record["ok"] = not problems
    return record


def main(argv=None, run=run_command):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("phase", choices=["apply", "verify"])
    parser.add_argument(
        "--reduce-motion", action="store_true",
        help="apply: turn Reduce Motion on as well (heavy leg only)",
    )
    parser.add_argument("--udid", required=True)
    parser.add_argument("--out", required=True)
    args = parser.parse_args(argv)
    out = pathlib.Path(args.out)
    try:
        data, current = _run_phase(args, out, run)
    except Exception as e:  # noqa: BLE001 - any failure must still leave a record
        data = _read_records(out) if args.phase == "verify" else {}
        expected = expected_levers(args.reduce_motion)
        if args.phase == "verify":
            expected = _apply_expectation(data) or expected_levers(True)
        current = _record("apply" if args.phase == "apply" else "end", args.udid, expected)
        current["problems"] = [f"{type(e).__name__}: {e}"]
        current["ok"] = False
        data[current["phase"]] = current
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(json.dumps(current, sort_keys=True))
    for problem in current["problems"]:
        print(f"::error::simulator load lever ({current['phase']}): {problem}")
    return 0 if current["ok"] else 1


def _read_records(out):
    """The record file as a dict; {} when it is missing, invalid or not an object."""
    try:
        data = json.loads(out.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def _apply_expectation(data):
    """The apply record's expected levers, or None when there is no usable one."""
    apply_record = data.get("apply")
    expected = apply_record.get("expected") if isinstance(apply_record, dict) else None
    if not isinstance(expected, dict) or set(expected) != {"apsd_off", "reduce_motion"}:
        return None
    return expected


def _run_phase(args, out, run):
    if args.phase == "apply":
        data = {"apply": apply(args.udid, args.reduce_motion, run=run)}
        current = data["apply"]
    else:
        data = _read_records(out)
        expected = _apply_expectation(data)
        if expected is None:
            # Without the apply record there is no expected set: check the
            # strictest one and fail regardless.
            current = verify(args.udid, expected_levers(True), run=run)
            current["problems"].append(f"no apply record with expected levers in {out}")
            current["ok"] = False
        else:
            current = verify(args.udid, expected, run=run)
        data["end"] = current
    return data, current


if __name__ == "__main__":
    sys.exit(main())
