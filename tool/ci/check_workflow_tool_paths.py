#!/usr/bin/env python3
"""Flags workflow `run:` steps that use a repo-relative tool/ci/ path from a
working directory that is not the repository root.

Usage: check_workflow_tool_paths.py [WORKFLOW.yaml ...]
       (default: every .github/workflows/*.y*ml under the current directory)

A step's effective working directory is its own `working-directory`, else the
job's `defaults.run.working-directory`, else the workflow's. Anything that is
not empty, `.` or `./` counts as not the root, including an unresolved
`${{ ... }}` expression, so the check fails closed. In such a step, a path like
`./tool/ci/x.sh` or `tool/ci/x.py` resolves against the wrong directory
(exit 127 on the Android legs). Use "$GITHUB_WORKSPACE/tool/ci/..." instead.

Exit status: 0 nothing flagged, 1 something flagged, 2 a file can't be read or
parsed (or none was found).
"""

from __future__ import annotations

import glob
import re
import sys

import yaml

# A tool/ci path that is not preceded by a path character, `$`, `}` or a
# quote: "$GITHUB_WORKSPACE/tool/ci/x" and "${DIR}/tool/ci/x" do not match.
RELATIVE_TOOL_CI = re.compile(r"(?<![\w/.$}\"'-])(?:\./)?tool/ci/[\w./-]+")


def is_root(wd) -> bool:
    return wd is None or str(wd).strip() in ("", ".", "./")


def default_wd(node):
    run = ((node or {}).get("defaults") or {}).get("run") or {}
    return run.get("working-directory")


def check_file(path: str) -> list[str]:
    with open(path, encoding="utf-8") as f:
        doc = yaml.safe_load(f)
    if not isinstance(doc, dict):
        raise ValueError("not a workflow mapping")
    problems = []
    workflow_wd = default_wd(doc)
    for job_id, job in (doc.get("jobs") or {}).items():
        job_wd = default_wd(job)
        for index, step in enumerate((job or {}).get("steps") or []):
            script = step.get("run") if isinstance(step, dict) else None
            if not isinstance(script, str):
                continue
            wd = step.get("working-directory")
            if wd is None:
                wd = job_wd if job_wd is not None else workflow_wd
            if is_root(wd):
                continue
            for line in script.splitlines():
                code = line.strip()
                if code.startswith("#"):
                    continue
                m = RELATIVE_TOOL_CI.search(code)
                if m:
                    name = step.get("name", f"step {index + 1}")
                    problems.append(
                        f"::error file={path}::job '{job_id}', step '{name}' runs "
                        f"'{m.group(0)}' with working-directory '{wd}'; use "
                        f'"$GITHUB_WORKSPACE/{m.group(0).removeprefix("./")}"'
                    )
    return problems


def main(argv: list[str]) -> int:
    paths = argv or sorted(
        glob.glob(".github/workflows/*.yaml") + glob.glob(".github/workflows/*.yml")
    )
    if not paths:
        print("::error::no workflow files found")
        return 2
    problems: list[str] = []
    for path in paths:
        try:
            problems += check_file(path)
        except (OSError, ValueError, yaml.YAMLError) as e:
            print(f"::error file={path}::cannot check workflow: {e}")
            return 2
    for p in problems:
        print(p)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
