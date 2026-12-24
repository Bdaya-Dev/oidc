#!/usr/bin/env python3
"""Fails when a workflow job's default shell would not fail a failing pipe.

A job-level `defaults.run` REPLACES the workflow-level `defaults.run` wholesale.
A job that sets only `working-directory` therefore falls back to GitHub's default
`bash -e {0}`, which has no pipefail, so `flutter build ... | tee log` exits 0
when the build fails. (Found in #546: the android job's shell was `bash -e {0}`.)

Rules, for every .github/workflows/*.y{a,}ml:
  1. A job-level `defaults.run` must set `shell`, and the shell must keep
     pipefail: the keyword `bash`, or a custom `bash ... pipefail ...` template.
  2. A workflow-level `defaults.run.shell`, when present, keeps pipefail too.

Run:  python3 tool/ci/check_workflow_shell.py [--self-test]
"""

import pathlib
import sys

import yaml

ROOT = pathlib.Path(__file__).resolve().parents[2]
WORKFLOWS = ROOT / ".github" / "workflows"
# Reusable workflows with no callers, which #545 deletes; not worth a fix that
# would conflict with that deletion.
EXEMPT = {"dart_package.yaml", "flutter_package.yaml"}


def keeps_pipefail(shell: str) -> bool:
    shell = shell.strip()
    return shell == "bash" or ("bash" in shell and "pipefail" in shell)


def check(doc: dict, label: str) -> list[str]:
    errors: list[str] = []
    top = (doc.get("defaults") or {}).get("run") or {}
    if "shell" in top and not keeps_pipefail(str(top["shell"])):
        errors.append(f"{label}: workflow defaults.run.shell {top['shell']!r} has no pipefail")
    for name, job in (doc.get("jobs") or {}).items():
        run = (job.get("defaults") or {}).get("run")
        if run is None:
            continue
        if "shell" not in run:
            errors.append(
                f"{label}: job {name!r} sets defaults.run without a shell, which drops the "
                "workflow default and falls back to `bash -e {0}` (no pipefail)"
            )
        elif not keeps_pipefail(str(run["shell"])):
            errors.append(f"{label}: job {name!r} defaults.run.shell {run['shell']!r} has no pipefail")
    return errors


def check_files() -> list[str]:
    errors: list[str] = []
    for path in sorted(list(WORKFLOWS.glob("*.yaml")) + list(WORKFLOWS.glob("*.yml"))):
        if path.name in EXEMPT:
            continue
        errors += check(yaml.safe_load(path.read_text(encoding="utf-8")), path.name)
    return errors


def self_test() -> int:
    good = {"jobs": {"a": {"defaults": {"run": {"shell": "bash", "working-directory": "x"}}}}}
    cases = [
        ("job defaults without shell", {"jobs": {"a": {"defaults": {"run": {"working-directory": "x"}}}}}),
        ("job shell without pipefail", {"jobs": {"a": {"defaults": {"run": {"shell": "bash -e {0}"}}}}}),
        ("job shell is sh", {"jobs": {"a": {"defaults": {"run": {"shell": "sh"}}}}}),
        ("workflow shell without pipefail", {"defaults": {"run": {"shell": "bash -e {0}"}}, "jobs": {}}),
    ]
    bad = 0
    if check(good, "good"):
        print("FALSE ALARM on a compliant job")
        bad += 1
    for label, doc in cases:
        if check(doc, label):
            print(f"killed   {label}")
        else:
            print(f"SURVIVED {label}")
            bad += 1
    for shell in ("bash", "bash -leo pipefail {0}"):
        if check({"jobs": {"a": {"defaults": {"run": {"shell": shell}}}}}, shell):
            print(f"FALSE ALARM on shell {shell!r}")
            bad += 1
    print("self-test " + ("FAILED" if bad else "ok"))
    return 1 if bad else 0


if __name__ == "__main__":
    if "--self-test" in sys.argv:
        sys.exit(self_test())
    problems = check_files()
    if problems:
        print("\n".join(f"::error::{p}" for p in problems))
        sys.exit(1)
    print("ok: every job-level defaults.run keeps pipefail")
