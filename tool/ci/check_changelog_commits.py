#!/usr/bin/env python3
"""Flag commits that melos would list in a package CHANGELOG by mistake.

`melos version` builds each package's CHANGELOG from `git log -- .` run in
the package folder, one entry per commit (merge commits are skipped, the
commits they bring in are not). A commit is listed when its Conventional
Commit type is one of feat, fix, bug, perf, refactor, revert or docs, or when
it is marked breaking. melos has no setting to filter types, scopes or paths,
so a `fix(ci): ...` commit that edits `packages/oidc/example/...` shows up in
oidc's CHANGELOG as a bug fix and bumps its version.

This script checks the commits of a pull request and fails when one of them
would do that:

* a listed type with a CI or test scope (`fix(ci)`, `feat(test)`, ...) that
  touches a published package, or
* a listed type other than docs whose changes to published packages are all
  in folders that don't ship to users (test/, example/, tool/, ...).

Usage: check_changelog_commits.py <base-ref> <head-ref>

Exit codes: 0 no problems, 1 problems found, 2 usage or git error.
Self-test: python3 -m unittest tool/ci/test_check_changelog_commits.py
"""

from __future__ import annotations

import os
import re
import subprocess
import sys
from dataclasses import dataclass

# Mirrors melos's `isVersionableCommit` (melos 7.8 lib/src/common/versioning.dart).
LISTED_TYPES = {"feat", "fix", "bug", "perf", "refactor", "revert", "docs"}

# Scopes that say "this is about CI or tests", which never belong in a
# package's release notes.
CI_SCOPES = {"ci", "test", "tests", "e2e"}

# Top-level folders and files inside a package that don't change what users
# of the package get from pub.dev.
NON_SHIPPING_DIRS = {
    "test",
    "integration_test",
    "patrol_test",
    "test_driver",
    "example",
    "tool",
    "coverage",
    "benchmark",
}
NON_SHIPPING_FILES = {
    "analysis_options.yaml",
    "dart_test.yaml",
    "pubspec_overrides.yaml",
    ".gitignore",
}

# Same header grammar as package:conventional_commit, which melos uses.
_HEADER = re.compile(
    r"^(?P<type>[a-zA-Z0-9_]+)(\((?P<scope>[a-zA-Z0-9\-_,\s\*]+)\))?(?P<breaking>!)?: ?(?P<description>.+)"
)


@dataclass
class Commit:
    sha: str
    message: str
    files: list[str]


@dataclass
class Problem:
    sha: str
    header: str
    packages: list[str]
    reason: str


def parse_header(message: str):
    """Returns (type, scopes, breaking) or None when melos would skip it."""
    header = message.split("\n", 1)[0]
    match = _HEADER.match(header)
    if match is None:
        return None
    scopes = [s.strip() for s in (match.group("scope") or "").split(",") if s.strip()]
    # package:conventional_commit lowercases the type and treats the text
    # "BREAKING: " or "BREAKING CHANGE: " anywhere in the message as breaking.
    breaking = (
        bool(match.group("breaking"))
        or "BREAKING: " in message
        or "BREAKING CHANGE: " in message
    )
    return match.group("type").lower(), scopes, breaking


def is_shipping(relative_path: str) -> bool:
    """Whether a path inside a package folder ships to package users."""
    parts = relative_path.split("/")
    if len(parts) > 1 and parts[0] in NON_SHIPPING_DIRS:
        return False
    if len(parts) == 1 and parts[0] in NON_SHIPPING_FILES:
        return False
    return True


def packages_touched(files: list[str], package_dirs: list[str]) -> dict[str, list[str]]:
    """Maps each package folder to the touched paths inside it, relative to it.

    A file counts for every package whose folder contains it, the way
    `git log -- .` in that folder would see it.
    """
    touched: dict[str, list[str]] = {}
    for path in files:
        for pkg in package_dirs:
            prefix = pkg.rstrip("/") + "/"
            if path.startswith(prefix):
                touched.setdefault(pkg, []).append(path[len(prefix):])
    return touched


def check_commit(commit: Commit, package_dirs: list[str]) -> Problem | None:
    parsed = parse_header(commit.message)
    if parsed is None:
        return None
    commit_type, scopes, breaking = parsed
    if not breaking and commit_type not in LISTED_TYPES:
        return None
    touched = packages_touched(commit.files, package_dirs)
    if not touched:
        return None
    header = commit.message.split("\n", 1)[0]
    names = sorted(os.path.basename(p.rstrip("/")) for p in touched)

    ci_scopes = sorted(set(s.lower() for s in scopes) & CI_SCOPES)
    if ci_scopes:
        return Problem(
            commit.sha,
            header,
            names,
            f"the scope ({', '.join(ci_scopes)}) says this is CI or test work, "
            f"but the type '{commit_type}' puts it in the CHANGELOG",
        )

    if commit_type == "docs" and not breaking:
        return None
    if all(not is_shipping(p) for paths in touched.values() for p in paths):
        return Problem(
            commit.sha,
            header,
            names,
            f"it only changes files that don't ship (tests, example, tool), "
            f"but the type '{commit_type}' puts it in the CHANGELOG",
        )
    return None


def discover_package_dirs(root: str) -> list[str]:
    """Published packages: packages/<name>/pubspec.yaml without publish_to: none."""
    result = []
    packages_root = os.path.join(root, "packages")
    for name in sorted(os.listdir(packages_root)):
        pubspec = os.path.join(packages_root, name, "pubspec.yaml")
        if not os.path.isfile(pubspec):
            continue
        with open(pubspec, encoding="utf-8") as f:
            text = f.read()
        if re.search(r"^publish_to:\s*['\"]?none['\"]?\s*$", text, re.MULTILINE):
            continue
        result.append(f"packages/{name}")
    return result


def git(*args: str) -> str:
    return subprocess.run(
        ["git", *args], check=True, capture_output=True, text=True, encoding="utf-8"
    ).stdout


def load_commits(base: str, head: str) -> list[Commit]:
    shas = git("rev-list", "--no-merges", "--reverse", f"{base}..{head}").split()
    commits = []
    for sha in shas:
        message = git("log", "-1", "--format=%B", sha).strip()
        files = git("diff-tree", "--no-commit-id", "--name-only", "-r", sha).split("\n")
        commits.append(Commit(sha, message, [f for f in files if f]))
    return commits


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print(__doc__.strip().split("\n\n")[0], file=sys.stderr)
        print("usage: check_changelog_commits.py <base-ref> <head-ref>", file=sys.stderr)
        return 2
    try:
        root = git("rev-parse", "--show-toplevel").strip()
        package_dirs = discover_package_dirs(root)
        commits = load_commits(argv[1], argv[2])
    except (subprocess.CalledProcessError, OSError) as error:
        print(f"git failed: {error}", file=sys.stderr)
        return 2

    problems = [p for c in commits if (p := check_commit(c, package_dirs))]
    print(f"Checked {len(commits)} commit(s) against {len(package_dirs)} published packages.")
    for p in problems:
        print(
            f"::error title=Commit type would reach a CHANGELOG::{p.sha[:10]} "
            f"\"{p.header}\" touches {', '.join(p.packages)}: {p.reason}."
        )
    if problems:
        print(
            "\nmelos lists feat, fix, perf, refactor, revert and docs commits in the\n"
            "CHANGELOG of every published package they touch. For work that only\n"
            "changes CI, tests or the example harness, use ci:, test: or chore:\n"
            "(for example `ci(oidc): ...` or `test(oidc_core): ...`), then reword\n"
            "the commit. See CONTRIBUTING.md, \"Commits and changelogs\"."
        )
        return 1
    print("No commit would put CI or test-only work in a package CHANGELOG.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
