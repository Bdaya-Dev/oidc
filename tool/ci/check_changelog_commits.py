#!/usr/bin/env python3
"""Flag commit subjects that melos would list in a package CHANGELOG by mistake.

`melos version` builds each package's CHANGELOG from `git log -- .` run in
the package folder, one entry per commit. A commit is listed when its
Conventional Commit type is one of feat, fix, bug, perf, refactor, revert or
docs, or when it is marked breaking. melos has no setting to filter types,
scopes or paths, so a `fix(ci): ...` commit that edits
`packages/oidc/example/...` shows up in oidc's CHANGELOG as a bug fix and
bumps its version.

What melos reads depends on how the pull request is merged:

* squash merge: one commit on main, whose subject is the PR title. For a PR
  with a single commit GitHub suggests that commit's subject instead; the
  person merging can edit it.
* merge commit: melos skips the merge commit itself but reads every commit
  of the branch.

A subject is a problem when it has a listed type and either

* a CI or test scope (`fix(ci)`, `feat(test)`, ...) and touches a published
  package, or
* (any listed type except docs) changes only files of published packages
  that don't ship to users (test/, example/, tool/, ...).

With `--title`, the script checks the PR title against the PR's whole diff
and fails when the title is a problem. A title can be edited at any time, so
nothing needs a rebase. Each commit is checked too, but commit problems are
warnings only, with what they mean for each merge method: pushed commits are
never required to change.

`--title-only` (with `--title`) skips the commit checks. CI uses it when
only the PR title or description was edited.

Without `--title` (local use, before pushing), commit problems fail.

Usage: check_changelog_commits.py <base-ref> <head-ref> [--title <PR title>] [--title-only]

Exit codes: 0 no problems or warnings only, 1 problems found, 2 usage or git
error.
Self-test: python3 -m unittest tool/ci/test_check_changelog_commits.py
"""

from __future__ import annotations

import os
import re
import subprocess
import sys
from dataclasses import dataclass

# Mirrors melos's `isVersionableCommit` (melos 7.x lib/src/common/versioning.dart).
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

ADVICE = (
    "melos lists feat, fix, perf, refactor, revert and docs commits in the "
    "CHANGELOG of every published package they touch. Work that only changes "
    "CI, tests or the example harness should use ci:, test: or chore:, for "
    "example `ci(oidc): ...` or `test(oidc_core): ...`. See CONTRIBUTING.md, "
    '"Commits and changelogs".'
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


def _user_facing_example_files(package_name: str) -> set[str]:
    """Files under example/ that users see on pub.dev, relative to example/.

    pub.dev's Example tab shows the first of these that exists
    (https://dart.dev/tools/pub/package-layout#examples), so a change to one
    of them changes the package page.
    """
    names = ["main", "example", package_name, f"{package_name}_example"]
    files = {"example.md", "example", "README.md", "README"}
    for name in names:
        files.add(f"{name}.dart")
        files.add(f"lib/{name}.dart")
    return files


def is_shipping(relative_path: str, package_name: str = "") -> bool:
    """Whether a path inside a package folder reaches the package's users.

    Tests, tooling and lint config don't. Most of example/ is an app or test
    harness and doesn't either, with two exceptions: the web redirect page
    (`example/web/redirect.html`), which the setup guides tell apps to copy,
    and the file pub.dev shows on the package's Example tab.
    """
    parts = relative_path.split("/")
    if len(parts) > 1 and parts[0] == "example":
        if parts[-1] == "redirect.html" and "web" in parts[1:-1]:
            return True
        return "/".join(parts[1:]) in _user_facing_example_files(package_name)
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
    """Returns why melos would list this subject by mistake, or None."""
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
    if all(
        not is_shipping(path, os.path.basename(pkg.rstrip("/")))
        for pkg, paths in touched.items()
        for path in paths
    ):
        return Problem(
            commit.sha,
            header,
            names,
            "it only changes files that don't ship (tests, example, tool), "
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
        # -z: without it git quotes names with non-ASCII bytes, quotes or
        # tabs, and the quoted form never matches a package folder.
        files = git("diff-tree", "-z", "--no-commit-id", "--name-only", "-r", sha).split("\0")
        commits.append(Commit(sha, message, [f for f in files if f]))
    return commits


def changed_files(base: str, head: str) -> list[str]:
    """Files the branch changes since it left base, which is what a squash merge adds."""
    return [f for f in git("diff", "-z", "--name-only", f"{base}...{head}").split("\0") if f]


def annotation(level: str, title: str, text: str) -> str:
    """A GitHub workflow command. They end at a newline, so keep it on one line."""
    return f"::{level} title={title}::{' '.join(text.split())}"


def write_summary(lines: list[str]) -> None:
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if not path:
        return
    with open(path, "a", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")


def parse_args(argv: list[str]):
    """Returns (base, head, title, title_only) or None on a usage error."""
    args = list(argv[1:])
    title = None
    title_only = "--title-only" in args
    if title_only:
        args.remove("--title-only")
    if "--title" in args:
        at = args.index("--title")
        if at + 1 >= len(args):
            return None
        title = args[at + 1]
        del args[at:at + 2]
    if len(args) != 2 or (title_only and title is None):
        return None
    return args[0], args[1], title, title_only


def main(argv: list[str]) -> int:
    parsed = parse_args(argv)
    if parsed is None:
        print(
            "usage: check_changelog_commits.py <base-ref> <head-ref> "
            "[--title <PR title>] [--title-only]",
            file=sys.stderr,
        )
        return 2
    base, head, title, title_only = parsed
    try:
        root = git("rev-parse", "--show-toplevel").strip()
        package_dirs = discover_package_dirs(root)
        commits = [] if title_only else load_commits(base, head)
        pr_files = changed_files(base, head) if title is not None else []
    except (subprocess.CalledProcessError, OSError) as error:
        print(f"git failed: {error}", file=sys.stderr)
        return 2

    commit_problems = [p for c in commits if (p := check_commit(c, package_dirs))]
    title_problem = None
    if title is not None:
        title_problem = check_commit(Commit("PR title", title, pr_files), package_dirs)

    if title_only:
        print(f"Checked the PR title against {len(package_dirs)} published packages.")
    else:
        print(f"Checked {len(commits)} commit(s) against {len(package_dirs)} published packages.")
    summary = ["## Changelog check", ""]

    if title is not None:
        if title_problem:
            print(annotation(
                "error",
                "PR title would reach a CHANGELOG",
                f'"{title}" touches {", ".join(title_problem.packages)}: '
                f"{title_problem.reason}. A squash merge uses the title as the "
                f"commit subject. Edit the PR title; no commit needs to change. {ADVICE}",
            ))
            summary.append(f"- PR title: fails, because {title_problem.reason}. Edit the title.")
        else:
            print(f'PR title passes: "{title}"')
            summary.append("- PR title: passes.")

    single_commit = len(commits) == 1
    for p in commit_problems:
        if title is not None:
            level = "warning"
            if single_commit:
                squash = (
                    "GitHub suggests this commit's subject for a squash merge of a "
                    "one-commit PR, so squash-merge and replace the suggested "
                    "subject with the PR title."
                )
            else:
                squash = "A squash merge uses the PR title instead, so squash-merge this PR."
            consequence = (
                "With a merge commit, this subject goes into the CHANGELOG of "
                f"{', '.join(p.packages)}. {squash} Pushed commits don't need to change."
            )
        else:
            level = "error"
            consequence = "Reword it before you push."
        print(annotation(
            level,
            "Commit subject would reach a CHANGELOG",
            f'{p.sha[:10]} "{p.header}" touches {", ".join(p.packages)}: '
            f"{p.reason}. {consequence}",
        ))
    if commit_problems:
        print("\n" + ADVICE)

    if title is not None:
        if title_only:
            summary.append("- Commits: not checked (only the title or description changed).")
        elif commit_problems:
            how = (
                "squash-merge it and use the PR title as the commit subject"
                if single_commit
                else "squash-merge it (the subject is the PR title)"
            )
            summary.append(
                f"- Commits: {len(commit_problems)} would be listed in a CHANGELOG if the PR "
                f"is merged with a merge commit (see the warnings). To keep them out, {how}."
            )
        else:
            summary.append("- Commits: none would put CI or test-only work in a CHANGELOG.")
        write_summary(summary)

    if title_problem or (title is None and commit_problems):
        return 1
    if not commit_problems and not title_only:
        print("No commit would put CI or test-only work in a package CHANGELOG.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
