#!/usr/bin/env python3
"""Prints a package's newest revision in `sdkmanager --list` output (stdin).

Usage: system_image_revision.py PACKAGE

The Android job puts it in the AVD cache key, so that a new system image makes
a new snapshot. Exit status: 0 printed, 1 the package is not listed.
"""

from __future__ import annotations

import sys


def revision(listing: str, package: str) -> str:
    found = []
    for line in listing.splitlines():
        cells = [cell.strip() for cell in line.split("|")]
        if len(cells) > 1 and cells[0] == package and cells[1].isdigit():
            found.append(int(cells[1]))
    if not found:
        raise ValueError(f"sdkmanager does not list {package}")
    return str(max(found))


def main(argv: list[str], listing: str | None = None) -> int:
    try:
        print(revision(sys.stdin.read() if listing is None else listing, argv[0]))
    except ValueError as error:
        print(f"::error::{error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
