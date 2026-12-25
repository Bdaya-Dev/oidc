#!/usr/bin/env python3
"""Applies and verifies the iOS simulator load levers for the E2E job.

Two settings inside the simulator, measured to cut host load on the 3-vCPU
macOS runners (run 51738112729):

  apsd off      The simulator's push daemon has no push courier to reach in
                CI and logs its reconnect loop at ~1,800 lines a second, which
                keeps diagnosticd busy.
  Reduce Motion UIKit replaces its slide and zoom animations with fades, so
                the simulator renders far fewer animation frames.

`apply` sets both and checks they took effect: `launchctl print` must report
apsd as not loaded (exit 113) and ReduceMotionEnabled must read back as 1.
`verify` repeats those reads after the tests. Each phase writes its record
into one JSON file (schema oidc.ios_sim_levers/1) and exits 1 when a check
fails, so a lever that did not take or did not hold fails the job.

Run:  python3 tool/ci/ios_sim_levers.py apply|verify --udid <udid> --out <json>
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


def run_command(args):
    p = subprocess.run(args, capture_output=True, text=True, check=False)
    return p.returncode, p.stdout


def _spawn(run, udid, *args):
    return run(["xcrun", "simctl", "spawn", udid, *args])


def _read_state(run, udid, record, problems):
    print_rc, _ = _spawn(run, udid, "launchctl", "print", APSD)
    record["apsd"]["print_rc"] = print_rc
    if print_rc != NOT_LOADED:
        problems.append(
            f"apsd is still loaded (launchctl print exit {print_rc}, expected {NOT_LOADED})"
        )
    read_rc, out = _spawn(run, udid, "defaults", "read", *MOTION)
    value = out.strip()
    record["reduce_motion"]["read_rc"] = read_rc
    record["reduce_motion"]["read"] = value
    if read_rc != 0 or value != "1":
        problems.append(
            f"Reduce Motion reads back {value!r} (exit {read_rc}), expected '1'"
        )


def _record(phase, udid):
    return {
        "schema": SCHEMA,
        "phase": phase,
        "udid": udid,
        "t": int(time.time()),
        "apsd": {},
        "reduce_motion": {},
    }


def apply(udid, run=run_command):
    record = _record("apply", udid)
    problems = []
    # Disable first so launchd does not start apsd again on demand.
    record["apsd"]["disable_rc"] = _spawn(run, udid, "launchctl", "disable", APSD)[0]
    record["apsd"]["bootout_rc"] = _spawn(run, udid, "launchctl", "bootout", APSD)[0]
    write_rc = _spawn(run, udid, "defaults", "write", *MOTION, "-bool", "true")[0]
    record["reduce_motion"]["write_rc"] = write_rc
    if write_rc != 0:
        problems.append(f"Reduce Motion write failed (exit {write_rc})")
    record["reduce_motion"]["notify_rc"] = _spawn(run, udid, "notifyutil", "-p", MOTION_NOTIFY)[0]
    _read_state(run, udid, record, problems)
    record["problems"] = problems
    record["ok"] = not problems
    return record


def verify(udid, run=run_command):
    record = _record("end", udid)
    problems = []
    _read_state(run, udid, record, problems)
    record["problems"] = problems
    record["ok"] = not problems
    return record


def main(argv=None, run=run_command):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("phase", choices=["apply", "verify"])
    parser.add_argument("--udid", required=True)
    parser.add_argument("--out", required=True)
    args = parser.parse_args(argv)
    out = pathlib.Path(args.out)
    if args.phase == "apply":
        data = {"apply": apply(args.udid, run=run)}
        current = data["apply"]
    else:
        try:
            data = json.loads(out.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            data = {}
        current = verify(args.udid, run=run)
        if "apply" not in data:
            current["problems"].append(f"no apply record in {out}")
            current["ok"] = False
        data["end"] = current
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(json.dumps(current, sort_keys=True))
    for problem in current["problems"]:
        print(f"::error::simulator load lever ({current['phase']}): {problem}")
    return 0 if current["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
