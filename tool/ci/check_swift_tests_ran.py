#!/usr/bin/env python3
"""Fails when a Swift XCTest method declared in the sources did not run.

Usage: check_swift_tests_ran.py XUNIT_XML SOURCE_DIR [SOURCE_DIR ...]

XUNIT_XML is the file `swift test --parallel --xunit-output XUNIT_XML` writes
(SwiftPM only writes XCTest results there in parallel mode). Every
`func testSomething()` declared in a .swift file under the source directories
must appear as a <testcase name="testSomething">, and every executed test case
must match a declaration. Names are counted, so two classes that both declare
testFoo need two executed testFoo cases.

Skipped tests: SwiftPM 6.0's xUnit writer has no skip marker, so a test that
throws XCTSkip is written like a pass and counts as run here. A <testcase> that
does carry <skipped> (other writers) is not counted.

XCTest only discovers zero-argument instance methods whose name starts with
"test" on an XCTestCase subclass. A method declared anywhere else (inside a
helper struct, or as private) compiles and is silently never run; this check
catches that from the run's own result file, not from console text.

Comments and string literals are skipped, so a commented-out test is not
counted as declared.

Exit status:
  0  every declared test ran
  1  a declared test did not run, or a test ran with no declaration found
     (each one is listed)
  2  bad usage, an unreadable or unparsable file, a report with no test
     cases, or no declared tests at all
"""

from __future__ import annotations

import collections
import os
import re
import sys
import xml.etree.ElementTree as ET

TEST_FUNC = re.compile(r"\bfunc\s+(test\w*)\s*\(\s*\)")
STRING_START = re.compile(r'(#*)("""|")')


def _skip_block_comment(src: str, i: int) -> int:
    """Returns the index just past the (possibly nested) block comment at i."""
    depth, j, n = 1, i + 2, len(src)
    while j < n and depth:
        if src.startswith("/*", j):
            depth, j = depth + 1, j + 2
        elif src.startswith("*/", j):
            depth, j = depth - 1, j + 2
        else:
            j += 1
    return j


def _skip_interpolation(src: str, i: int) -> int:
    """Returns the index just past the `)` that closes an interpolation.

    i is just after the opening `\\(`. The interpolated text is Swift code, so
    comments, nested strings (which may hold their own interpolations) and
    parentheses are followed until the matching `)`.
    """
    depth, j, n = 0, i, len(src)
    while j < n:
        if src.startswith("//", j):
            k = src.find("\n", j)
            j = n if k == -1 else k
        elif src.startswith("/*", j):
            j = _skip_block_comment(src, j)
        elif (m := STRING_START.match(src, j)) and (m.group(1) or src[j] == '"'):
            j = _skip_string(src, m)
        elif src[j] == "(":
            depth, j = depth + 1, j + 1
        elif src[j] == ")":
            if depth == 0:
                return j + 1
            depth, j = depth - 1, j + 1
        else:
            j += 1
    return j


def _skip_string(src: str, m: re.Match[str]) -> int:
    """Returns the index just past the string literal that m starts.

    m matches the opening delimiter: any number of `#`, then `"` or `\"\"\"`.
    A string with n `#` closes with the quote and n `#`, and its escapes and
    interpolations start with a backslash followed by n `#`.
    """
    hashes, quote = m.group(1), m.group(2)
    close = quote + hashes
    escape = "\\" + hashes
    j, n = m.end(), len(src)
    while j < n:
        if src.startswith(escape, j):
            k = j + len(escape)
            if src.startswith("(", k):
                j = _skip_interpolation(src, k + 1)
            else:
                j = k + 1
            continue
        if src.startswith(close, j):
            return j + len(close)
        if quote == '"' and src[j] == "\n":
            return j  # unterminated single-line string: stop at the line end
        j += 1
    return j


def strip_comments_and_strings(src: str) -> str:
    """Replaces Swift comments and string literals with spaces.

    Handles nested block comments, line comments, single-line and multi-line
    (triple-quoted) strings, raw strings with any number of `#`, and string
    interpolations, whose code can hold quotes, comments and further strings.
    Newlines are kept so the output lines up with the input.
    """
    out: list[str] = []
    i, n = 0, len(src)

    def blank(text: str) -> str:
        return "".join(c if c == "\n" else " " for c in text)

    while i < n:
        if src.startswith("//", i):
            j = src.find("\n", i)
            j = n if j == -1 else j
        elif src.startswith("/*", i):
            j = _skip_block_comment(src, i)
        elif (m := STRING_START.match(src, i)) and (m.group(1) or src[i] == '"'):
            j = _skip_string(src, m)
        else:
            out.append(src[i])
            i += 1
            continue
        out.append(blank(src[i:j]))
        i = j
    return "".join(out)


def _raise(e: OSError) -> None:
    raise e


def declared_tests(dirs: list[str]) -> collections.Counter[str]:
    names: collections.Counter[str] = collections.Counter()
    for d in dirs:
        if not os.path.isdir(d):
            raise OSError(f"not a directory: {d}")
        # By default os.walk skips a directory it cannot list; raise instead,
        # so main exits 2 rather than checking part of the tree.
        for root, _, files in os.walk(d, onerror=_raise):
            for f in sorted(files):
                if f.endswith(".swift"):
                    with open(os.path.join(root, f), encoding="utf-8") as fh:
                        code = strip_comments_and_strings(fh.read())
                    names.update(TEST_FUNC.findall(code))
    return names


def executed_tests(xunit_path: str) -> collections.Counter[str]:
    root = ET.parse(xunit_path).getroot()
    cases = list(root.iter("testcase"))
    if not cases:
        raise ValueError(f"{xunit_path}: the report has no <testcase> entries")
    names: collections.Counter[str] = collections.Counter()
    for case in cases:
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
    except (OSError, ET.ParseError, UnicodeDecodeError, ValueError) as e:
        print(f"check_swift_tests_ran: {type(e).__name__}: {e}", file=sys.stderr)
        return 2
    if not declared:
        print("check_swift_tests_ran: no `func test...()` declarations found", file=sys.stderr)
        return 2
    missing = declared - executed
    unseen = executed - declared
    print(
        f"check_swift_tests_ran: {sum(declared.values())} declared, "
        f"{sum(executed.values())} executed, {sum(missing.values())} declared but not run, "
        f"{sum(unseen.values())} run without a found declaration"
    )
    for name, count in sorted(missing.items()):
        suffix = f" ({count} declarations)" if count > 1 else ""
        print(f"::error::Swift test declared but never run: {name}{suffix}")
    # A test that ran but has no declaration here means the source scan
    # missed something (a parser blind spot, or a source dir left out), so the
    # declared set can't be trusted to be complete either.
    for name, count in sorted(unseen.items()):
        suffix = f" ({count} runs)" if count > 1 else ""
        print(f"::error::Swift test ran but no declaration was found: {name}{suffix}")
    return 1 if missing or unseen else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
