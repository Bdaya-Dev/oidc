#!/usr/bin/env python3
"""Check a PR title against the changelog that melos would write from it.

`melos version` builds each package's CHANGELOG from `git log -- .` run in
the package folder, one entry per commit. A commit is listed when its
Conventional Commit type is one of feat, fix, bug, perf, refactor, revert or
docs, or when it is marked breaking. melos has no setting to filter types,
scopes or paths, so a `fix(ci): ...` commit that edits
`packages/oidc/example/...` shows up in oidc's CHANGELOG as a bug fix and
bumps its version.

The merge queue squashes each PR into one commit on main. Its subject is the
PR title and its body is blank, so the title is all that melos reads. The
check fails when:

* the title has a listed type and a CI or test scope (`fix(ci)`,
  `feat(test)`, ...) and the PR touches a published package;
* the title has a listed type other than docs and the PR changes only files
  of published packages that don't ship to users (test/, example/, tool/,
  ...);
* the PR changes files that ship, the title has no `!`, and a commit of it is
  breaking and either has a listed type or itself changes files that ship. The
  blank body drops the commit's footers, so the major version bump would be
  lost. A PR that ships nothing breaks nothing for users. `!` is the only
  breaking marker looked for in the title.

A breaking commit that belongs to another PR which is already on the base
branch is skipped: the base has a commit with its subject followed by
` (#N)`, the subject the merge queue gave that PR's squash.

Merge commits are not checked. CI passes origin/<base branch> as <base-ref>,
freshly fetched: the base SHA of the event can lag behind it, and a branch
that merged a newer main would then count main's commits and files as its own.

Usage: check_changelog_commits.py <base-ref> <head-ref> --title <PR title>

Exit codes: 0 no problems, 1 problems found, 2 usage or git error.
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

# The pages in example/web/ that apps copy.
REDIRECT_PAGES = {"redirect.html", "redirect_5x.html"}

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


# Conventional Commits 1.0.0 (https://www.conventionalcommits.org/en/v1.0.0/):
# a breaking change is marked by `!` before the colon of the subject (§13) or
# by a `BREAKING CHANGE: ` footer (§11, §12), `BREAKING-CHANGE` being a synonym
# (§16). The token must be uppercase (§15). Footers start after a blank line
# and are `token: value` or `token #value` lines (§8, §9); a value may go on
# over further lines (§10), and may follow blank lines.
_BREAKING_SUBJECT = re.compile(r"^[A-Za-z0-9_-]+(\([^()]*\))?!:")
_FOOTER = re.compile(r"^(BREAKING[ -]CHANGE|[A-Za-z0-9-]+)(: | #)")
_BREAKING_FOOTER = re.compile(r"^BREAKING[ -]CHANGE: ")


def is_breaking(message: str) -> bool:
    """Whether a commit message declares a breaking change."""
    subject, *rest = message.splitlines() or [""]
    if _BREAKING_SUBJECT.match(subject):
        return True
    in_footers = False
    after_blank = False
    for line in rest:
        if after_blank and _FOOTER.match(line):
            in_footers = True
        if in_footers and _BREAKING_FOOTER.match(line):
            return True
        after_blank = not line.strip()
    return False


def title_has_bang(title: str) -> bool:
    """Whether melos reads a `!` in the title."""
    match = _HEADER.match(title)
    return match is not None and bool(match.group("breaking"))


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
    harness and doesn't either, with two exceptions: the web redirect pages
    (`example/web/redirect.html`, and `redirect_5x.html` next to it for oidc
    5.x), which the setup guides tell apps to copy, and the file pub.dev shows
    on the package's Example tab.
    """
    parts = relative_path.split("/")
    if len(parts) > 1 and parts[0] == "example":
        if parts[-1] in REDIRECT_PAGES and "web" in parts[1:-1]:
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


def touches_shipping(touched: dict[str, list[str]]) -> bool:
    """Whether any file of packages_touched() reaches a package's users."""
    return any(
        is_shipping(path, os.path.basename(pkg.rstrip("/")))
        for pkg, paths in touched.items()
        for path in paths
    )


def hidden_breaking_commits(
    title: str, commits: list[Commit], files: list[str], package_dirs: list[str]
) -> list[Commit]:
    """The breaking commits that the squash would lose.

    None when the title has `!`, or when the PR changes nothing that ships.
    A breaking commit counts when melos lists its type, because the `!` may
    announce a break made by another commit, or when its own files ship.
    """
    if title_has_bang(title) or not touches_shipping(packages_touched(files, package_dirs)):
        return []
    result = []
    for commit in commits:
        if not is_breaking(commit.message):
            continue
        parsed = parse_header(commit.message)
        listed = parsed is not None and parsed[0] in LISTED_TYPES
        if listed or touches_shipping(packages_touched(commit.files, package_dirs)):
            result.append(commit)
    return result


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
    if not touches_shipping(touched):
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
    """The commits in head and not in base, oldest first."""
    shas = git("rev-list", "--no-merges", "--reverse", head, f"^{base}").split()
    commits = []
    for sha in shas:
        message = git("log", "-1", "--format=%B", sha).strip()
        # -z: without it git quotes names with non-ASCII bytes, quotes or
        # tabs, and the quoted form never matches a package folder.
        files = git("diff-tree", "-z", "--no-commit-id", "--name-only", "-r", sha).split("\0")
        commits.append(Commit(sha, message, [f for f in files if f]))
    return commits


def squashed_on_base(commit: Commit, base: str) -> bool:
    """Whether base gained `<subject> (#N)` since the commit's history left it."""
    subject = commit.message.split("\n", 1)[0]
    squash = re.compile(re.escape(subject) + r" \(#\d+\)")
    subjects = git("log", "-z", "--format=%s", base, f"^{commit.sha}").split("\0")
    return any(squash.fullmatch(s) for s in subjects)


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
    """Returns (base, head, title) or None on a usage error."""
    args = argv[1:]
    if len(args) != 4 or args[2] != "--title":
        return None
    return args[0], args[1], args[3]


def main(argv: list[str]) -> int:
    parsed = parse_args(argv)
    if parsed is None:
        print(
            "usage: check_changelog_commits.py <base-ref> <head-ref> --title <PR title>",
            file=sys.stderr,
        )
        return 2
    base, head, title = parsed
    try:
        root = git("rev-parse", "--show-toplevel").strip()
        package_dirs = discover_package_dirs(root)
        commits = load_commits(base, head)
        pr_files = changed_files(base, head)
    except (subprocess.CalledProcessError, OSError) as error:
        print(f"git failed: {error}", file=sys.stderr)
        return 2

    print(f"Checked {len(commits)} commit(s) against {len(package_dirs)} published packages.")
    summary = ["## Changelog check", ""]
    failed = False

    problem = check_commit(Commit("PR title", title, pr_files), package_dirs)
    if problem:
        failed = True
        print(annotation(
            "error",
            "PR title would reach a CHANGELOG",
            f'"{title}" touches {", ".join(problem.packages)}: {problem.reason}. '
            "The merge queue uses the title as the commit subject. Edit the PR "
            f"title. {ADVICE}",
        ))
        summary.append(f"- PR title fails, because {problem.reason}. Edit the title.")

    try:
        breaking = [
            c
            for c in hidden_breaking_commits(title, commits, pr_files, package_dirs)
            if not squashed_on_base(c, base)
        ]
    except (subprocess.CalledProcessError, OSError) as error:
        print(f"git failed: {error}", file=sys.stderr)
        return 2
    if breaking:
        failed = True
        listed = ", ".join(f'{c.sha[:10]} "{c.message.splitlines()[0]}"' for c in breaking)
        print(annotation(
            "error",
            "PR title hides a breaking change",
            f"Breaking commit(s): {listed}. The merge queue squashes the PR with "
            'a blank body, so add "!" before the colon of the PR title, for '
            "example `feat(oidc_core)!: ...`.",
        ))
        summary.append('- PR title fails, because a commit is breaking. Add "!" to the title.')

    if not failed:
        print(f'PR title passes: "{title}"')
        summary.append("- PR title passes.")
    write_summary(summary)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
