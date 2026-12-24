#!/usr/bin/env python3
"""Reads an Android SDK package's revision from its source.properties.

Every SDK package that sdkmanager installs (emulator, ndk;<v>, cmake;<v>, ...)
has a source.properties with a `Pkg.Revision=<dotted version>` line. That file
is the package's own record of what is installed, so CI reads it instead of
running the package's binaries (the emulator's `-version` starts QEMU, which
needs display and audio libraries) or grepping their output.

Usage:
  sdk_package_revision.py SOURCE_PROPERTIES [--expect REVISION]

Prints the revision. Exit status:
  0   the file has a valid Pkg.Revision (and, with --expect, it is REVISION or
      REVISION followed by more dotted parts: 37.3.10 matches 37.3.10.0)
  3   valid, but not the expected revision (--expect only)
  1   the file is missing, unreadable, or has no valid Pkg.Revision
  64  bad arguments
"""

from __future__ import annotations

import re
import sys

_VERSION = re.compile(r"^\d+(\.\d+)*$")


def parse_properties(text: str) -> dict[str, str]:
    """The key/value pairs of a Java .properties file (no line continuations,
    which source.properties files do not use)."""
    values: dict[str, str] = {}
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line[0] in "#!":
            continue
        cut = min((i for i in (line.find("="), line.find(":")) if i >= 0), default=-1)
        if cut < 0:
            continue
        values[line[:cut].strip()] = line[cut + 1 :].strip()
    return values


def revision(text: str) -> str | None:
    """Pkg.Revision when it is a dotted number, else None."""
    value = parse_properties(text).get("Pkg.Revision")
    if value is None or not _VERSION.match(value):
        return None
    return value


def matches(actual: str, expected: str) -> bool:
    return actual == expected or actual.startswith(expected + ".")


def main(argv: list[str]) -> int:
    expected = None
    args = list(argv)
    if "--expect" in args:
        i = args.index("--expect")
        if i + 1 >= len(args):
            print("usage: sdk_package_revision.py SOURCE_PROPERTIES [--expect REVISION]", file=sys.stderr)
            return 64
        expected = args[i + 1]
        del args[i : i + 2]
        if not _VERSION.match(expected):
            print(f"--expect must be a dotted version, got {expected!r}", file=sys.stderr)
            return 64
    if len(args) != 1:
        print("usage: sdk_package_revision.py SOURCE_PROPERTIES [--expect REVISION]", file=sys.stderr)
        return 64
    path = args[0]
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            text = f.read()
    except OSError as e:
        print(f"::error::cannot read {path}: {type(e).__name__}")
        return 1
    actual = revision(text)
    if actual is None:
        print(f"::error::{path} has no valid Pkg.Revision")
        return 1
    print(actual)
    if expected is not None and not matches(actual, expected):
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
