#!/usr/bin/env python3
"""Says whether a property-list file holds any keys.

Usage: plist_has_keys.py FILE

Exit status:
  0  the file is a plist whose top-level dictionary (or array) is not empty
  1  the file does not exist, or holds an empty plist
  2  the file exists but can't be read or parsed

Used to tell whether the example app's sandbox preferences still hold a test
run's tokens: after `defaults delete`, cfprefsd leaves an empty plist behind
that `defaults read` still answers for. A file that can't be parsed is an
error, never "empty", so callers fail closed.
"""

from __future__ import annotations

import os
import plistlib
import sys


def main(argv: list[str]) -> int:
    if len(argv) != 1:
        print("usage: plist_has_keys.py FILE", file=sys.stderr)
        return 2
    path = argv[0]
    if not os.path.exists(path):
        return 1
    try:
        with open(path, "rb") as f:
            data = plistlib.load(f)
    except Exception as e:  # noqa: BLE001 -- any failure to read is an error
        print(f"plist_has_keys: cannot read {os.path.basename(path)}: {type(e).__name__}", file=sys.stderr)
        return 2
    return 0 if data else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
