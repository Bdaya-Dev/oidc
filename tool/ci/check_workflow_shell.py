#!/usr/bin/env python3
"""Fails on the shell traps our workflows have hit: a default shell that would
not fail a failing pipe, a name bash keeps for itself, and `exit` in a login
shell.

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
<<<<<<< HEAD
     the command never sees the value. Quoted text and trailing comments are
     flagged too, on purpose; the way out is to reword the line.
=======
     the command never sees the value.
  5. No `run:` script under a login shell (`bash -l`, workflow and composite
     action steps alike) calls `exit` outside a subshell. `exit` there runs
     ~/.bash_logout, whose clear_console fails on a runner, so `exit 0` ends
     the step with status 1. Let the last command set the status instead.
>>>>>>> ci/mac-shortage-followup

Run:  python3 tool/ci/check_workflow_shell.py [--self-test]
"""

import pathlib
import re
import sys
import tempfile

import yaml

ROOT = pathlib.Path(__file__).resolve().parents[2]
WORKFLOWS = ROOT / ".github" / "workflows"
<<<<<<< HEAD
=======
ACTIONS = ROOT / ".github" / "actions"
# Reusable workflows with no callers, which #545 deletes; not worth a fix that
# would conflict with that deletion.
EXEMPT = {"dart_package.yaml", "flutter_package.yaml"}


>>>>>>> ci/mac-shortage-followup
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


def is_login(shell: str) -> bool:
    words = shell.split()
    return bool(words) and words[0].endswith("bash") and any(
        w == "--login" or re.fullmatch(r"-[a-z]*l[a-z]*", w) for w in words[1:])


# What a script is read as: a comment, a quoted string, an escape, a here
# document's start, or one of the characters and words that matter.
SHELL_TOKEN = re.compile(r"""
    (?P<comment>(?<![^\s;&|()])\#[^\n]*)
  | (?P<quoted>'[^']*'|"(?:\\.|[^"\\])*")
  | (?P<escape>\\.)
  | (?P<heredoc>(?<!<)<<(?!<)-?[ \t]*\\?(?P<q>['"]?)(?P<end>[A-Za-z_]\w*)(?P=q))
  | (?P<open>\()
  | (?P<close>\))
  | (?P<newline>\n)
  | (?P<exit>(?<![^\s;&|{})])exit(?![^\s;&|)]))
""", re.X | re.S)
# `exit` is a command only after one of these, or at the start of a line.
# `command`, `builtin` and leading redirections still run it in this shell.
BEFORE_COMMAND = re.compile(r"(?:^|[;&|{)!]|(?<![\w-])(?:then|do|else))[ \t]*"
                            r"(?:(?:command|builtin|\d*>&?[ \t]*[^\s;&|()]+)[ \t]+)*$")


def login_exits(script: str) -> list[str]:
    """The lines of [script] that call `exit` in the script's own shell."""
    found, depth, pending, pos = [], 0, [], 0
    while m := SHELL_TOKEN.search(script, pos):
        pos = m.end()
        kind = m.lastgroup
        if kind == "heredoc":
            pending.append(m.group("end"))
        elif kind == "open":
            depth += 1
        elif kind == "close":
            # A `case` pattern closes a paren it never opened.
            depth = max(depth - 1, 0)
        elif kind == "newline":
            # The bodies of the here documents this line started.
            for end in pending:
                done = re.compile(rf"^[ \t]*{end}$", re.M).search(script, pos)
                # No end line: not a here document but, say, a shift in
                # `$((1<<bits))`, so read on.
                if done:
                    pos = done.end()
            pending = []
        elif kind == "exit" and not depth:
            start = script.rfind("\n", 0, m.start()) + 1
            if BEFORE_COMMAND.search(script[start:m.start()]):
                found.append(script[start:].split("\n", 1)[0].strip())
    return found


def login_errors(doc: dict, label: str) -> list[str]:
    errors: list[str] = []
    top = ((doc.get("defaults") or {}).get("run") or {}).get("shell")
    jobs = dict(doc.get("jobs") or {})
    if "runs" in doc:  # a composite action
        jobs["composite"] = doc["runs"]
    for name, job in jobs.items():
        default = ((job.get("defaults") or {}).get("run") or {}).get("shell", top)
        for i, step in enumerate(job.get("steps") or []):
            if not is_login(str(step.get("shell") or default or "")):
                continue
            for line in login_exits(str(step.get("run") or "")):
                errors.append(f"{label}: job {name!r} step {step.get('name') or i!r} calls exit "
                              f"in a login shell: {line}")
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
    return errors + env_errors(doc, label) + run_errors(doc, label) + login_errors(doc, label)


def check_files(workflows=WORKFLOWS, actions=ACTIONS) -> list[str]:
    errors: list[str] = []
<<<<<<< HEAD
    for path in sorted(list(WORKFLOWS.glob("*.yaml")) + list(WORKFLOWS.glob("*.yml"))):
=======
    for path in sorted(list(workflows.glob("*.yaml")) + list(workflows.glob("*.yml"))):
        if path.name in EXEMPT:
            continue
>>>>>>> ci/mac-shortage-followup
        errors += check(yaml.safe_load(path.read_text(encoding="utf-8")), path.name)
    for path in sorted(actions.glob("*/action.y*ml")):
        errors += login_errors(yaml.safe_load(path.read_text(encoding="utf-8")),
                               f"{path.parent.name}/{path.name}")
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
    login = "bash -leo pipefail {0}"

    def step(run, **kw):
        return {"jobs": {"a": {"steps": [{"run": run, "shell": login, **kw}]}}}

    for text in ["exit 0", 'exit "$rc"', "a || exit 1", "[ -f x ] && exit",
                 "if a; then exit 0; fi", "for f in *; do\n  exit 2\ndone",
                 "f() { exit 1; }", "case $x in\n  a) exit 0 ;;\nesac",
                 "cat <<EOF\ntext\nEOF\nexit 0", "x=$(date)\nexit 0",
                 "echo 'a\n(' \\(\nexit 0", "x=$((1<<bits))\nexit 1",
                 "(( a << n ))\nexit 1", "command exit 1", "builtin exit 1",
                 ">&2 exit 1", "a || 2>/dev/null exit 1"]:
        if not check(step(text), text):
            print(f"SURVIVED login exit {text!r}")
            bad += 1
    for text in ["(exit 1)", "x=$(a || exit 1)", "( cd x\n  exit 0 )", "echo exit 0",
                 "# then exit 0", 'echo "; exit 0"', "trap 'exit 1' INT", "on_exit 1",
                 "cat <<'EOF'\nexit 0\nEOF", "python3 - <<-PY\n\texit(0)\n\tPY",
                 '[ "$rc" -eq 0 ]']:
        if check(step(text), text):
            print(f"FALSE ALARM on login run {text!r}")
            bad += 1
    inherited = {"defaults": {"run": {"shell": login}},
                 "jobs": {"a": {"steps": [{"run": "exit 0"}]}}}
    job_default = {"jobs": {"a": {"defaults": {"run": {"shell": login}},
                                  "steps": [{"run": "exit 0"}]}}}
    composite = {"runs": {"steps": [{"run": "exit 0", "shell": login}]}}
    for label, doc in [("workflow default", inherited), ("job default", job_default),
                       ("composite action", composite)]:
        if not login_errors(doc, label):
            print(f"SURVIVED login exit under a {label}")
            bad += 1
    with tempfile.TemporaryDirectory() as d:
        action = pathlib.Path(d, "x", "action.yaml")
        action.parent.mkdir()
        action.write_text(yaml.safe_dump(composite), encoding="utf-8")
        if not check_files(pathlib.Path(d, "none"), pathlib.Path(d)):
            print("SURVIVED login exit in a composite action file")
            bad += 1
    for shell in ("bash", "bash -eo pipefail {0}", "pwsh"):
        if check(step("exit 0", shell=shell), shell):
            print(f"FALSE ALARM on exit under {shell!r}")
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
    print("ok: every job-level defaults.run keeps pipefail; no env or run script sets a bash-owned name; "
          "no login-shell step calls exit")
