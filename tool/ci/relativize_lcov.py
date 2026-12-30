#!/usr/bin/env python3
"""Rewrites the SF: paths of lcov files to repository-relative POSIX paths.

Every job that produces a coverage file runs this on its own runner, the only
place that knows where its checkout is, before the file is scrubbed and
uploaded. tool/ci/coverage_flags.py refuses any path that was not rewritten.

Usage:
  relativize_lcov.py --workspace DIR --base DIR [--repo-rooted]
                     [--drop-unhit] FILE...

--workspace      the job's $GITHUB_WORKSPACE.
--base           the directory the tests ran in, relative to the workspace;
                 relative SF: paths (flutter test writes these) start there.
--repo-rooted    a leading "/" that is not the workspace means the repository
                 root, which is what combine_coverage writes.

--drop-unhit     leave out each file of which no line ran.

A path that resolves outside the workspace, or does not name a .dart file
(compiled JavaScript, say, which Codecov cannot map to a source), exits 1, and
then no file is rewritten.
"""

import argparse
import os
import posixpath
import re
import sys

import merge_lcov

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
            path = relative(value.strip(), workspace, base, repo_rooted)
            if not path.endswith(".dart"):
                raise ValueError(f"SF:{value.strip()} is not a Dart source")
            line = f"SF:{path}\n"
        out.append(line)
    return out


def drop_unhit(lines):
    """`lines` without the records that hold no line that ran."""
    out, record, hit = [], [], False
    for line in lines:
        record.append(line)
        key, _, value = line.strip().partition(":")
        if key == "DA" and value.split(",")[1] != "0":
            hit = True
        if key == "end_of_record":
            if hit:
                out += record
            record, hit = [], False
    return out


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--workspace", required=True)
    parser.add_argument("--base", required=True)
    parser.add_argument("--repo-rooted", action="store_true")
    parser.add_argument("--drop-unhit", action="store_true")
    parser.add_argument("files", nargs="+")
    args = parser.parse_args(argv)

    results, failed = {}, False
    for path in args.files:
        try:
            with open(path, encoding="utf-8", newline="") as f:
                lines = f.readlines()
            if args.drop_unhit:
                # Dropping records must not hide what merge_lcov would refuse.
                merge_lcov.read(lines, {})
            results[path] = rewrite(lines, args.workspace, args.base, args.repo_rooted)
        except (OSError, ValueError) as e:
            print(f"::error::relativize_lcov: {path}: {e}")
            failed = True
    if failed:
        return 1
    for path, lines in results.items():
        if args.drop_unhit:
            lines = drop_unhit(lines)
        with open(path, "w", encoding="utf-8", newline="") as f:
            f.writelines(lines)
        print(f"relativize_lcov: {path}: {sum(l.startswith('SF:') for l in lines)} source path(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
