#!/usr/bin/env python3
"""Fails when a workflow job leaves its token permissions to the repository.

Every job under .github/workflows/ must have `permissions`, its own or the
workflow's, so what its token may do is in the file rather than in a repository
setting. `write-all` is refused, and so is a key given twice: GitHub rejects
such a workflow, but a YAML load keeps the last value without a word, and git
can merge two identical blocks in different places into one file.

Run:  python3 tool/ci/check_workflow_permissions.py
"""

import pathlib
import sys

import yaml

WORKFLOWS = pathlib.Path(__file__).resolve().parents[2] / ".github" / "workflows"


class UniqueKeys(yaml.SafeLoader):
    """SafeLoader that refuses a mapping with a repeated key."""

    def construct_mapping(self, node, deep=False):
        seen = set()
        for key, _ in node.value:
            name = self.construct_object(key, deep=deep)
            if name in seen:
                raise yaml.constructor.ConstructorError(
                    None, None, f"duplicate key {name!r}", key.start_mark)
            seen.add(name)
        return super().construct_mapping(node, deep=deep)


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
        try:
            doc = yaml.load(path.read_text(encoding="utf-8"), UniqueKeys)
        except yaml.constructor.ConstructorError as e:
            found.append(f"{path.name}: {e.problem} on line "
                         f"{e.problem_mark.line + 1}")
            continue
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
