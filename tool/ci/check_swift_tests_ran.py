#!/usr/bin/env python3
"""Fails when a Swift XCTest method declared in the sources did not run.

Usage: check_swift_tests_ran.py XUNIT_XML SOURCE_DIR [SOURCE_DIR ...]

XUNIT_XML is the file `swift test --parallel --xunit-output XUNIT_XML` writes
(SwiftPM only writes XCTest results there in parallel mode). Every
`func testSomething()` declared in a .swift file under the source directories
must appear as a <testcase name="testSomething"> without <skipped>. Names are
counted, so two classes that both declare testFoo need two executed testFoo
cases.

XCTest only discovers zero-argument instance methods whose name starts with
"test" on an XCTestCase subclass. A method declared anywhere else (inside a
helper struct, or as private) compiles and is silently never run; this check
catches that from the run's own result file, not from console text.

Comments and string literals are skipped, so a commented-out test is not
counted as declared.

Exit status:
  0  every declared test ran
  1  at least one declared test did not run (each one is listed)
  2  bad usage, an unreadable or unparsable file, or no declared tests at all
"""

from __future__ import annotations

import collections
import os
import re
import sys
import xml.etree.ElementTree as ET

TEST_FUNC = re.compile(r"\bfunc\s+(test\w*)\s*\(\s*\)")
STRING_START = re.compile(r'(#*)("""|")')


def strip_comments_and_strings(src: str) -> str:
    """Replaces Swift comments and string literals with spaces.

    Handles nested block comments, line comments, single-line and multi-line
    (triple-quoted) strings, and raw strings with any number of `#`. Newlines
    are kept so the output lines up with the input.
    """
    out: list[str] = []
    i, n = 0, len(src)

    def blank(text: str) -> str:
        return "".join(c if c == "\n" else " " for c in text)

    while i < n:
        if src.startswith("//", i):
            j = src.find("\n", i)
            j = n if j == -1 else j
            out.append(blank(src[i:j]))
            i = j
            continue
        if src.startswith("/*", i):
            depth, j = 1, i + 2
            while j < n and depth:
                if src.startswith("/*", j):
                    depth, j = depth + 1, j + 2
                elif src.startswith("*/", j):
                    depth, j = depth - 1, j + 2
                else:
                    j += 1
            out.append(blank(src[i:j]))
            i = j
            continue
        m = STRING_START.match(src, i)
        if m and (m.group(1) or src[i] == '"'):
            hashes, quote = m.group(1), m.group(2)
            close = quote + hashes
            j = m.end()
            while j < n:
                if not hashes and src[j] == "\\":
                    j += 2
                    continue
                if src.startswith(close, j):
                    j += len(close)
                    break
                if quote == '"' and src[j] == "\n":
                    break  # unterminated single-line string: stop at the line end
                j += 1
            out.append(blank(src[i:j]))
            i = j
            continue
        out.append(src[i])
        i += 1
    return "".join(out)


def declared_tests(dirs: list[str]) -> collections.Counter[str]:
    names: collections.Counter[str] = collections.Counter()
    for d in dirs:
        if not os.path.isdir(d):
            raise OSError(f"not a directory: {d}")
        for root, _, files in os.walk(d):
            for f in sorted(files):
                if f.endswith(".swift"):
                    with open(os.path.join(root, f), encoding="utf-8") as fh:
                        code = strip_comments_and_strings(fh.read())
                    names.update(TEST_FUNC.findall(code))
    return names


def executed_tests(xunit_path: str) -> collections.Counter[str]:
    root = ET.parse(xunit_path).getroot()
    names: collections.Counter[str] = collections.Counter()
    for case in root.iter("testcase"):
        if case.find("skipped") is not None:
            continue
        name = case.get("name", "")
        if name.endswith("()"):
            name = name[:-2]
        names[name] += 1
    return names


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print("usage: check_swift_tests_ran.py XUNIT_XML SOURCE_DIR [SOURCE_DIR ...]", file=sys.stderr)
        return 2
    xunit, dirs = argv[0], argv[1:]
    try:
        declared = declared_tests(dirs)
        executed = executed_tests(xunit)
    except (OSError, ET.ParseError, UnicodeDecodeError) as e:
        print(f"check_swift_tests_ran: {type(e).__name__}: {e}", file=sys.stderr)
        return 2
    if not declared:
        print("check_swift_tests_ran: no `func test...()` declarations found", file=sys.stderr)
        return 2
    missing = declared - executed
    print(
        f"check_swift_tests_ran: {sum(declared.values())} declared, "
        f"{sum(executed.values())} executed, {sum(missing.values())} declared but not run"
    )
    if missing:
        for name, count in sorted(missing.items()):
            suffix = f" ({count} declarations)" if count > 1 else ""
            print(f"::error::Swift test declared but never run: {name}{suffix}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
