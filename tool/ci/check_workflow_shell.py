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
  3. No `env:` (workflow, job or step) sets a name bash keeps for itself.
     Bash ignores or overwrites these, so a script reading `$GROUPS` gets
     the user's group ids instead of the value the workflow set.
  4. No `run:` script assigns one either, as a command prefix
     (`GROUPS=x cmd`), a plain assignment or after export/local/declare:
     the command never sees the value. Quoted text and trailing comments are
     flagged too, on purpose; the way out is to reword the line.

Run:  python3 tool/ci/check_workflow_shell.py [--self-test]
"""

import pathlib
import re
import sys

import yaml

ROOT = pathlib.Path(__file__).resolve().parents[2]
WORKFLOWS = ROOT / ".github" / "workflows"
# Reusable workflows with no callers, which #545 deletes; not worth a fix that
# would conflict with that deletion.
EXEMPT = {"dart_package.yaml", "flutter_package.yaml"}


# Bash variables whose value comes from bash, not the environment
# (bash(1), "Shell Variables").
BASH_OWNED = {
    "BASHPID", "BASH_ARGC", "BASH_ARGV", "BASH_COMMAND", "BASH_LINENO", "BASH_SOURCE",
    "BASH_SUBSHELL", "EPOCHREALTIME", "EPOCHSECONDS", "EUID", "FUNCNAME", "GROUPS",
    "HISTCMD", "LINENO", "OLDPWD", "PIPESTATUS", "PPID", "PWD", "RANDOM", "SECONDS",
    "SHLVL", "SRANDOM", "UID",
}


# An assignment to one of those names: at a word start, not `$NAME=` or
# `"NAME=` (text, not an assignment), and not `NAME==`.
RESERVED_ASSIGNMENT = re.compile(
    r"(?<![\w$\{./\-\"'=])(" + "|".join(sorted(BASH_OWNED)) + r")=(?!=)")


def run_errors(doc: dict, label: str) -> list[str]:
    errors: list[str] = []
    for name, job in (doc.get("jobs") or {}).items():
        for i, step in enumerate(job.get("steps") or []):
            for line in str(step.get("run") or "").splitlines():
                if line.lstrip().startswith("#"):
                    continue
                m = RESERVED_ASSIGNMENT.search(line)
                if m:
                    errors.append(f"{label}: job {name!r} step {step.get('name') or i!r} assigns "
                                  f"{m.group(1)}, a name bash sets itself: {line.strip()}")
    return errors


def env_errors(doc: dict, label: str) -> list[str]:
    errors: list[str] = []

    def scan(env, where):
        for key in env or {}:
            if str(key) in BASH_OWNED:
                errors.append(f"{label}: {where} env {key} is a name bash sets itself; rename it")
    scan(doc.get("env"), "workflow")
    for name, job in (doc.get("jobs") or {}).items():
        scan(job.get("env"), f"job {name!r}")
        for i, step in enumerate(job.get("steps") or []):
            scan(step.get("env"), f"job {name!r} step {step.get('name') or i!r}")
    return errors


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
    return errors + env_errors(doc, label) + run_errors(doc, label)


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
        ("step env GROUPS", {"jobs": {"a": {"steps": [{"env": {"GROUPS": "x"}, "run": "echo"}]}}}),
        ("job env RANDOM", {"jobs": {"a": {"env": {"RANDOM": "1"}}}}),
        ("workflow env PWD", {"env": {"PWD": "/"}, "jobs": {}}),
        ("run prefix GROUPS", {"jobs": {"a": {"steps": [{"run": "GROUPS=$g python3 x.py"}]}}}),
        ("run export RANDOM", {"jobs": {"a": {"steps": [{"run": "echo\nexport RANDOM=1"}]}}}),
        ("run assignment after ;", {"jobs": {"a": {"steps": [{"run": "cd x; UID=0 make"}]}}}),
        ("run local SECONDS", {"jobs": {"a": {"steps": [{"run": "f() { local SECONDS=3; }"}]}}}),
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
    for text in ['echo "$GROUPS"', '[ "$PWD" = / ]', 'echo "UID=$UID"', "MY_GROUPS=1 x",
                 "# GROUPS=1 in a comment", "x=${PWD}/y"]:
        if run_errors({"jobs": {"a": {"steps": [{"run": text}]}}}, text):
            print(f"FALSE ALARM on run {text!r}")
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
    print("ok: every job-level defaults.run keeps pipefail; no env or run script sets a bash-owned name")
