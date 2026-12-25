#!/usr/bin/env python3
"""Redacts, then guards against, the self-hosted machine owner's identity in
files about to be uploaded as CI artifacts.

The self-hosted Mac is the owner's own laptop, and its paths carry their
username: the workspace is /Users/<user>/actions-runners/..., and simulator
and coverage files embed it. Artifacts are public on a public repository.

Usage:
  scrub_host_identity.py [--check-only] [--allow-empty] PATH...

--allow-empty: a path list that matches no file passes instead of failing
(for uploads that tolerate missing files).

PATH may be a file, a directory (walked recursively, hidden files included) or
a glob. HOST_HOME (the home directory, e.g. /Users/alice) and HOST_USER (the
login name) come from the environment; both must be set and non-empty.

Redaction rewrites text files and .gz files in place:
  * every occurrence of HOST_HOME            -> /Users/runner
  * HOST_USER as a whole word                -> runner
Binary files (.png, .mp4, .zip, ...) are checked but not rewritten.

Guard (always runs, exit 1 on any finding): HOST_HOME, or HOST_USER as a whole
word, is still present in any file. Output is file names and counts only.
"""

from __future__ import annotations

import glob
import gzip
import os
import re
import sys

PLACEHOLDER_HOME = b"/Users/runner"
PLACEHOLDER_USER = b"runner"
BINARY_SUFFIXES = (".png", ".jpg", ".jpeg", ".mp4", ".mov", ".zip", ".xcresult")


def expand(paths: list[str]) -> list[str]:
    files: list[str] = []
    for p in paths:
        matches = glob.glob(p, recursive=True) or [p]
        for m in matches:
            if os.path.isdir(m):
                for root, _, names in os.walk(m):
                    files.extend(os.path.join(root, n) for n in names)
            elif os.path.isfile(m):
                files.append(m)
    return sorted(set(files))


def patterns(home: bytes, user: bytes) -> tuple[re.Pattern[bytes], re.Pattern[bytes]]:
    return (
        re.compile(re.escape(home)),
        re.compile(rb"(?<![A-Za-z0-9_-])" + re.escape(user) + rb"(?![A-Za-z0-9_-])"),
    )


def read(path: str) -> bytes:
    with open(path, "rb") as f:
        data = f.read()
    return gzip.decompress(data) if path.endswith(".gz") else data


def write(path: str, data: bytes) -> None:
    if path.endswith(".gz"):
        data = gzip.compress(data)
    with open(path, "wb") as f:
        f.write(data)


def redact(data: bytes, home_re: re.Pattern[bytes], user_re: re.Pattern[bytes]) -> bytes:
    data = home_re.sub(PLACEHOLDER_HOME, data)
    return user_re.sub(PLACEHOLDER_USER, data)


def count(data: bytes, home_re: re.Pattern[bytes], user_re: re.Pattern[bytes]) -> int:
    return len(home_re.findall(data)) + len(user_re.findall(data))


def shown(path: str) -> str:
    """[path] for the job log: relative when under the current directory,
    else just the file name, so the log never carries the home path."""
    try:
        rel = os.path.relpath(path)
    except ValueError:  # another drive (Windows)
        return os.path.basename(path)
    return os.path.basename(path) if rel.startswith("..") else rel


def main(argv: list[str]) -> int:
    check_only = "--check-only" in argv
    allow_empty = "--allow-empty" in argv
    paths = [a for a in argv if a not in ("--check-only", "--allow-empty")]
    home = os.environ.get("HOST_HOME", "").rstrip("/").encode()
    user = os.environ.get("HOST_USER", "").encode()
    if not home or not user:
        print("::error::scrub_host_identity: HOST_HOME and HOST_USER must both be set")
        return 2
    home_re, user_re = patterns(home, user)
    files = expand(paths)
    if not files:
        if allow_empty:
            print("scrub_host_identity: no files matched; nothing to check (--allow-empty)")
            return 0
        print("::error::scrub_host_identity: none of the given paths matched a file")
        return 1
    findings = 0
    for path in files:
        try:
            data = read(path)
        except (OSError, EOFError, gzip.BadGzipFile) as e:
            # The exception's own text carries the full path, home included:
            # print only its type.
            print(f"::error::scrub_host_identity: cannot read {shown(path)}: {type(e).__name__}")
            findings += 1
            continue
        binary = path.endswith(BINARY_SUFFIXES)
        if not check_only and not binary and count(data, home_re, user_re):
            data = redact(data, home_re, user_re)
            write(path, data)
            print(f"redacted host identity in {shown(path)}")
        left = count(data, home_re, user_re)
        if left:
            print(f"::error::{shown(path)}: the self-hosted machine's home path or username is still present ({left} occurrence(s))")
            findings += 1
    print(f"scrub_host_identity: {len(files)} file(s) checked, {findings} with findings")
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
