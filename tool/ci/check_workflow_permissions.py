#!/usr/bin/env python3
"""Fails when a workflow job leaves its token permissions to the repository.

Every job under .github/workflows/ must have `permissions`, its own or the
workflow's, so what its token may do is in the file rather than in a repository
setting. `write-all` is refused.

Run:  python3 tool/ci/check_workflow_permissions.py
"""

import pathlib
import sys

import yaml

WORKFLOWS = pathlib.Path(__file__).resolve().parents[2] / ".github" / "workflows"


def errors(doc, label):
    found = []
    for name, job in (doc.get("jobs") or {}).items():
        own = job.get("permissions")
        stated = own if own is not None else doc.get("permissions")
        if stated is None:
            found.append(f"{label}: job `{name}` has no `permissions`, "
                         "its own or the workflow's")
        elif stated == "write-all":
            found.append(f"{label}: job `{name}` has `write-all`")
    return found


def repository_errors():
    found = []
    for path in sorted(WORKFLOWS.glob("*.y*ml")):
        doc = yaml.safe_load(path.read_text(encoding="utf-8"))
        found += errors(doc, path.name)
    return found


def main():
    found = repository_errors()
    for message in found:
        print(f"::error::{message}")
    if found:
        sys.exit(1)
    print("ok: every workflow job states its token permissions")


if __name__ == "__main__":
    main()
