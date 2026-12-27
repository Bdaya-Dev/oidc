#!/usr/bin/env python3
"""Rewrites the SF: paths of lcov files to repository-relative POSIX paths.

Every job that produces a coverage file runs this on its own runner, the only
place that knows where its checkout is, before the file is scrubbed and
uploaded. tool/ci/coverage_flags.py refuses any path that was not rewritten.

Usage:
  relativize_lcov.py --workspace DIR --base DIR [--repo-rooted]
                     [--allow-missing] FILE...

--workspace      the job's $GITHUB_WORKSPACE.
--base           the directory the tests ran in, relative to the workspace;
                 relative SF: paths (flutter test writes these) start there.
--repo-rooted    a leading "/" that is not the workspace means the repository
                 root, which is what combine_coverage writes.
--allow-missing  skip a FILE that does not exist.

A path that resolves outside the workspace exits 1, and then no file is
rewritten.
"""

import argparse
import os
import posixpath
import re
import sys

DRIVE = re.compile(r"^[A-Za-z]:")


def posix(path):
    """Forward slashes, and an upper-case drive letter: Windows reports it in
    either case. The rest of a path keeps its case."""
    path = path.replace("\\", "/")
    return path[0].upper() + path[1:] if DRIVE.match(path) else path


def relative(path, workspace, base, repo_rooted=False):
    """`path`, as written after SF:, relative to the repository root."""
    root = posixpath.normpath(posix(workspace)).rstrip("/") + "/"
    p = posix(path)
    if p.startswith("/") or DRIVE.match(p):
        p = posixpath.normpath(p)
        if p.startswith(root):
            return p[len(root):]
        rooted = p.lstrip("/")
        # A path under the repository root always starts with one of its
        # entries, so a system path like /usr/... is still refused.
        if repo_rooted and p.startswith("/") and os.path.exists(os.path.join(workspace, rooted)):
            return rooted
    else:
        p = posixpath.normpath(posixpath.join(posix(base), p))
        if p != ".." and not p.startswith("../"):
            return p
    raise ValueError(f"SF:{path} is outside the workspace {workspace}")


def rewrite(lines, workspace, base, repo_rooted=False):
    out = []
    for line in lines:
        # An lcov line is KEY:value; only SF holds a path.
        key, sep, value = line.rstrip("\r\n").partition(":")
        if key == "SF" and sep:
            line = f"SF:{relative(value.strip(), workspace, base, repo_rooted)}\n"
        out.append(line)
    return out


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--workspace", required=True)
    parser.add_argument("--base", required=True)
    parser.add_argument("--repo-rooted", action="store_true")
    parser.add_argument("--allow-missing", action="store_true")
    parser.add_argument("files", nargs="+")
    args = parser.parse_args(argv)

    results, failed = {}, False
    for path in args.files:
        if args.allow_missing and not os.path.exists(path):
            print(f"relativize_lcov: {path} does not exist, skipped")
            continue
        try:
            with open(path, encoding="utf-8", newline="") as f:
                results[path] = rewrite(f.readlines(), args.workspace, args.base, args.repo_rooted)
        except (OSError, ValueError) as e:
            print(f"::error::relativize_lcov: {path}: {e}")
            failed = True
    if failed:
        return 1
    for path, lines in results.items():
        with open(path, "w", encoding="utf-8", newline="") as f:
            f.writelines(lines)
        print(f"relativize_lcov: {path}: {sum(l.startswith('SF:') for l in lines)} source path(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
