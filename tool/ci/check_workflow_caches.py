#!/usr/bin/env python3
"""Checks the rules that keep the repository's Actions cache under its limit
and Gradle's downloads rare. Over the limit, GitHub evicts the least recently
used entries, and jobs then fetch from Maven Central, which answers 429.

Usage: check_workflow_caches.py [REPOSITORY_ROOT]

In every workflow and composite action:
  * no combined actions/cache step: it saves on pull requests too;
  * actions/cache/save only under a condition that requires the main branch;
  * gradle/actions/setup-gradle is read-only off the default branch;
  * the Flutter SDK is cached only on macOS: elsewhere the 1.6 to 1.8 GB entry
    restores no faster than the SDK installs;
  * an AVD snapshot is generated only on the main branch, which can save it;
  * AVD caches are under ~/.android, their key holds a version and the system
    image revision, and the snapshot is checked before a save;
  * a save after a continue-on-error bootstrap requires its success;
  * a .android path is saved before any step that runs tests on the emulator;
  * a job copies ci-repositories.init.gradle before it first runs Gradle.

Exit status: 0 nothing flagged, 1 something flagged.
"""

from __future__ import annotations

import pathlib
import re
import sys

import yaml

MAIN = "github.ref == 'refs/heads/main'"
INIT_SCRIPT = "ci-repositories.init.gradle"
SNAPSHOT = ".android/avd/test.avd/snapshots/default_boot"
RUNS_TESTS = re.compile(r"patrol(_plus)?(\.bat)? (test|develop)|connected\w*AndroidTest")
RUNS_GRADLE = re.compile(r"gradlew|flutter build (apk|appbundle)")


def check_steps(label: str, steps: list) -> list[str]:
    problems = []
    configured = False
    snapshot_checked = False
    bootstrap = None
    used = False  # a step so far has run the app on the emulator
    for index, step in enumerate(steps):
        where = f"{label}, step {step.get('name', index)!r}"
        uses = str(step.get("uses", ""))
        condition = str(step.get("if", ""))
        options = step.get("with") or {}
        script = str(step.get("run", ""))
        if uses.startswith("actions/cache@"):
            problems.append(f"{where}: actions/cache saves on every ref; "
                            "use actions/cache/restore and actions/cache/save")
        if uses.startswith("actions/cache/save@") and (
                MAIN not in condition or "||" in condition):
            problems.append(f"{where}: save only when {MAIN}")
        if uses.startswith("actions/cache/") and "FLUTTER_SDK_CACHE" in str(options) \
                and "runner.os == 'macOS'" not in condition:
            problems.append(f"{where}: the Flutter SDK is cached only on macOS")
        if uses.startswith("gradle/actions/setup-gradle@") and \
                options.get("cache-disabled") is not True and \
                "default_branch" not in str(options.get("cache-read-only", "")):
            problems.append(f"{where}: set cache-read-only off the default branch")
        if step.get("continue-on-error") and options.get("run-bootstrap"):
            bootstrap = step.get("id", "")
        if uses.startswith("actions/cache/save@") and bootstrap is not None \
                and f"steps.{bootstrap}.outcome == 'success'" not in condition:
            problems.append(f"{where}: save only when the bootstrap succeeded")
        if uses.startswith("actions/cache/") and "avd" in str(options):
            key = str(options.get("key", ""))
            if "cache-primary-key" not in key and not (
                    re.match(r"avd-v\d+-image\$\{\{", key)):
                problems.append(f"{where}: the AVD key starts avd-v<n>-image<revision>")
            paths = str(options.get("path", "")).split()
            if not all(path.startswith("~/.android/") for path in paths):
                problems.append(f"{where}: the emulator keeps AVDs under ~/.android")
            if uses.startswith("actions/cache/save@") and not snapshot_checked:
                problems.append(f"{where}: check {SNAPSHOT} exists before saving")
        if uses.startswith("actions/cache/save@") \
                and ".android" in str(options.get("path", "")) and used:
            problems.append(f"{where}: save the AVD before the tests use it")
        # The step that makes the snapshot boots the emulator and nothing else.
        used = used or bool(RUNS_TESTS.search(script + str(options.get("script", "")))) or (
            uses.startswith("reactivecircus/android-emulator-runner@")
            and options.get("force-avd-creation") is not True)
        snapshot_checked = snapshot_checked or SNAPSHOT in script
        if uses.startswith("reactivecircus/android-emulator-runner@") \
                and options.get("force-avd-creation") is True \
                and (MAIN not in condition or "||" in condition):
            problems.append(f"{where}: make a snapshot only where it is saved, {MAIN}")
        if INIT_SCRIPT in script:
            configured = True
            if f"$GITHUB_WORKSPACE/tool/ci/gradle/{INIT_SCRIPT}" not in script:
                problems.append(f"{where}: copy {INIT_SCRIPT} from $GITHUB_WORKSPACE")
        elif RUNS_GRADLE.search(script) and not configured:
            problems.append(f"{where}: runs Gradle before {INIT_SCRIPT} is installed")
    return problems


def check(root) -> list[str]:
    root = pathlib.Path(root)
    files = sorted([*root.glob(".github/workflows/*.y*ml"),
                    *root.glob(".github/actions/*/action.y*ml")])
    if not files:
        return [f"no workflow or action found under {root}"]
    problems = []
    for path in files:
        name = path.relative_to(root).as_posix()
        document = yaml.safe_load(path.read_text(encoding="utf-8"))
        jobs = dict(document.get("jobs") or {})
        if "runs" in document:
            jobs["action"] = document["runs"]
        for job, body in jobs.items():
            problems.extend(check_steps(f"{name}:{job}", body.get("steps") or []))
    return problems


def main(argv: list[str]) -> int:
    sys.stdout.reconfigure(errors="replace")
    problems = check(argv[0] if argv else ".")
    for problem in problems:
        print(f"::error::{problem}")
    print(f"cache rules: {len(problems)} problem(s)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
