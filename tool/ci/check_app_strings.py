#!/usr/bin/env python3
"""Checks that a built app bundle does, or does not, contain a byte string.

Usage: check_app_strings.py (--absent|--present) STRING APP_DIR

Scans every regular file under APP_DIR (symlinks are skipped: they point at
files the walk reaches anyway, or outside the bundle) for STRING as UTF-8
bytes. --absent exits 1 naming each file that holds it; --present exits 1
when none does. Exits 2 on bad usage, a missing APP_DIR, a bundle with no
files, or a file or directory it cannot read, so a gate never passes on an
empty, wrong or partly read path.

The CocoaPods steps of macos_integration.yaml use it to prove that the
DEBUG-only dev.bdaya.oidc_darwin/test_hooks channel is compiled into the debug
builds and left out of the release builds.
"""

import os
import sys

CHUNK = 1 << 16


def file_contains(path, needle):
    """Whether the file at path holds needle, read in chunks."""
    keep = len(needle) - 1
    tail = b""
    with open(path, "rb") as f:
        while True:
            block = f.read(CHUNK)
            if not block:
                return False
            data = tail + block
            if needle in data:
                return True
            tail = data[-keep:] if keep else b""


def _raise(e):
    raise e


def files_under(root):
    # By default os.walk skips a directory it cannot list; raise instead, so
    # main exits 2 rather than passing on part of the bundle.
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False, onerror=_raise):
        dirnames.sort()
        for name in sorted(filenames):
            path = os.path.join(dirpath, name)
            if os.path.islink(path) or not os.path.isfile(path):
                continue
            yield path


def main(argv):
    if len(argv) != 4 or argv[1] not in ("--absent", "--present"):
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        return 2
    mode, text, root = argv[1], argv[2], argv[3]
    if not text:
        print("::error::check_app_strings: the string is empty")
        return 2
    if not os.path.isdir(root):
        print(f"::error::check_app_strings: {root} is not a directory")
        return 2
    needle = text.encode("utf-8")
    scanned = 0
    holders = []
    try:
        for path in files_under(root):
            scanned += 1
            if file_contains(path, needle):
                holders.append(os.path.relpath(path, root).replace(os.sep, "/"))
    except OSError as e:
        print(f"::error::check_app_strings: {e}")
        return 2
    if scanned == 0:
        print(f"::error::check_app_strings: no files under {root}")
        return 2
    print(f"check_app_strings: {scanned} files under {root}, "
          f"{len(holders)} hold {text!r}")
    if mode == "--absent" and holders:
        for h in holders:
            print(f"::error::{text!r} found in {root.rstrip('/')}/{h}")
        return 1
    if mode == "--present" and not holders:
        print(f"::error::{text!r} found in no file under {root}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
