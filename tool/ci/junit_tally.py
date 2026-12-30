#!/usr/bin/env python3
"""Decides a test run's result from its JUnit XML reports.

Gradle writes one JUnit XML file per device for `connectedAndroidTest`, under
build/app/outputs/androidTest-results/connected/. With PatrolJUnitRunner each
Dart test is one <testcase>. This reads those files instead of the "Total: N"
line patrol prints.

Usage:
  junit_tally.py [--min-tests N] [--min-file FILE=N]... [--json PATH]
                 [--expectations JSON --leg LEG] PATH...

PATH is a JUnit XML file or a directory searched recursively for *.xml.

The run passes when:
  * at least one report file was found, and every one parses as XML with
    <testsuite> or <testsuites> at the root;
  * each <testsuite>'s tests/failures/errors/skipped attributes, where
    present, agree with the <testcase> elements it contains;
  * no <testcase> has a <failure> or <error>;
  * no test name appears twice;
  * no <testcase> is skipped, unless leg LEG of JSON
    (packages/oidc/example/tool/patrol_expected_tests.json) names it in
    "allowed_skips" (`<file> <test name>`); with a leg, its "tests" is also the
    exact number of test cases;
  * at least N test cases ran (passed or failed; skipped ones don't count),
    because a run that executes nothing reports success too;
  * for each --min-file FILE=N, at least N of the cases that ran came from
    that Dart test file. PatrolJUnitRunner names each case
    `runDartTest[<file> <test name>]`, and the file is the first word inside
    the brackets. An overall floor alone can be met by the wrong files.

Exit codes: 0 pass, 1 a check failed, 64 bad arguments. Failures are printed as
GitHub ::error:: annotations, and a Markdown table is appended to
$GITHUB_STEP_SUMMARY when that is set.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import re
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field

SCHEMA = "oidc.junit_tally/1"
EXPECTATIONS_SCHEMA = "oidc.patrol_expected_tests/1"

_PATROL_CASE = re.compile(r"^runDartTest\[(\S+)\s")


def dart_test_file(case_name: str) -> str | None:
    """The Dart test file a PatrolJUnitRunner case came from, or None."""
    m = _PATROL_CASE.match(case_name)
    return m.group(1) if m else None


@dataclass
class Case:
    suite: str
    classname: str
    name: str
    outcome: str  # passed | failed | error | skipped
    message: str = ""
    seconds: float | None = None


@dataclass
class Tally:
    files: list[str] = field(default_factory=list)
    cases: list[Case] = field(default_factory=list)
    errors: list[str] = field(default_factory=list)

    def count(self, outcome: str) -> int:
        return sum(1 for c in self.cases if c.outcome == outcome)

    @property
    def executed(self) -> int:
        return sum(1 for c in self.cases if c.outcome != "skipped")

    def to_json(self) -> dict:
        return {
            "schema": SCHEMA,
            "ok": not self.errors,
            "files": self.files,
            "totals": {
                "tests": len(self.cases),
                "passed": self.count("passed"),
                "failed": self.count("failed"),
                "error": self.count("error"),
                "skipped": self.count("skipped"),
            },
            "cases": [c.__dict__ for c in self.cases],
            "errors": self.errors,
        }


def find_reports(paths: list[str]) -> tuple[list[str], list[str]]:
    """Expands PATH arguments into report files. Returns (files, errors)."""
    files: list[str] = []
    errors: list[str] = []
    for p in paths:
        if os.path.isdir(p):
            found = sorted(
                os.path.join(root, name)
                for root, _, names in os.walk(p)
                for name in names
                if name.endswith(".xml")
            )
            if not found:
                errors.append(f"{p}: no JUnit XML report in this directory")
            files.extend(found)
        elif os.path.isfile(p):
            files.append(p)
        else:
            errors.append(f"{p}: does not exist")
    return files, errors


def _int_attr(elem: ET.Element, name: str) -> int | None:
    raw = elem.get(name)
    if raw is None:
        return None
    try:
        return int(raw)
    except ValueError:
        return -1


def _case(suite: str, elem: ET.Element) -> Case:
    classname = elem.get("classname", "")
    name = elem.get("name", "")
    try:
        seconds = float(elem.get("time", ""))
    except ValueError:
        seconds = None
    for tag, outcome in (("failure", "failed"), ("error", "error")):
        child = elem.find(tag)
        if child is not None:
            text = child.get("message") or (child.text or "")
            return Case(suite, classname, name, outcome, text.strip()[:2000], seconds)
    if elem.find("skipped") is not None:
        return Case(suite, classname, name, "skipped", "", seconds)
    return Case(suite, classname, name, "passed", "", seconds)


_PATROL_NAME = re.compile(r"^runDartTest\[(.*)\]$", re.DOTALL)


def dart_test_name(case_name: str) -> str:
    """`<file> <test name>` of a PatrolJUnitRunner case, else the case name."""
    m = _PATROL_NAME.match(case_name)
    return m.group(1) if m else case_name


def read_leg(path: str, leg: str) -> tuple[int, dict[str, str]]:
    """(tests, allowed_skips) of one leg. Raises ValueError if it doesn't fit."""
    with open(path, encoding="utf-8") as f:
        document = json.load(f)
    if document.get("schema") != EXPECTATIONS_SCHEMA:
        raise ValueError(f"not an {EXPECTATIONS_SCHEMA} document")
    entry = document.get("legs", {}).get(leg)
    if not isinstance(entry, dict):
        raise ValueError(f'no leg "{leg}"')
    tests = entry.get("tests")
    skips = entry.get("allowed_skips", {})
    if not isinstance(tests, int) or tests < 1:
        raise ValueError(f'leg "{leg}" needs a positive integer "tests"')
    if not isinstance(skips, dict) or not all(
        isinstance(r, str) and r.strip() for r in skips.values()
    ):
        raise ValueError(f'leg "{leg}": "allowed_skips" must map names to reasons')
    return tests, skips


def tally(
    paths: list[str],
    min_tests: int,
    min_per_file: dict[str, int] | None = None,
    expected_tests: int | None = None,
    allowed_skips: dict[str, str] | None = None,
) -> Tally:
    result = Tally()
    files, errors = find_reports(paths)
    result.files = files
    result.errors.extend(errors)
    if not paths:
        result.errors.append("no report path was given")
    elif not files and not errors:
        result.errors.append("no JUnit XML report was found")

    for path in files:
        try:
            root = ET.parse(path).getroot()
        except (ET.ParseError, OSError) as e:
            result.errors.append(f"{path}: not a readable XML report ({e})")
            continue
        if root.tag == "testsuite":
            suites = [root]
        elif root.tag == "testsuites":
            suites = root.findall("testsuite")
        else:
            result.errors.append(
                f"{path}: root element is <{root.tag}>, not <testsuite> or <testsuites>"
            )
            continue
        for suite in suites:
            suite_name = suite.get("name", "")
            cases = [_case(suite_name, tc) for tc in suite.iter("testcase")]
            result.cases.extend(cases)
            observed = {
                "tests": len(cases),
                "failures": sum(c.outcome == "failed" for c in cases),
                "errors": sum(c.outcome == "error" for c in cases),
                "skipped": sum(c.outcome == "skipped" for c in cases),
            }
            for attr, actual in observed.items():
                declared = _int_attr(suite, attr)
                if declared is not None and declared != actual:
                    result.errors.append(
                        f"{path}: <testsuite name=\"{suite_name}\"> declares "
                        f"{attr}={suite.get(attr)} but contains {actual}"
                    )

    for c in result.cases:
        if c.outcome in ("failed", "error"):
            detail = f": {c.message.splitlines()[0]}" if c.message else ""
            result.errors.append(f"{c.outcome}: {c.classname}.{c.name}{detail}")

    seen: set[str] = set()
    for c in result.cases:
        if c.name in seen:
            result.errors.append(
                f"{dart_test_name(c.name)} is reported more than once. A repeat "
                "can hide a test that never ran from the count."
            )
        seen.add(c.name)

    for c in result.cases:
        name = dart_test_name(c.name)
        if c.outcome == "skipped" and name not in (allowed_skips or {}):
            result.errors.append(f"skipped, which is not allowed: {name}")
    if files and expected_tests is not None and len(result.cases) != expected_tests:
        result.errors.append(
            f"{len(result.cases)} test case(s), and this leg expects exactly "
            f"{expected_tests}"
        )

    if files:
        for test_file, floor in (min_per_file or {}).items():
            ran = sum(
                1
                for c in result.cases
                if c.outcome != "skipped" and dart_test_file(c.name) == test_file
            )
            if ran < floor:
                result.errors.append(
                    f"{ran} test(s) from {test_file} ran, expected at least {floor}"
                )

    if files and result.executed < min_tests:
        result.errors.append(
            f"{result.executed} test(s) ran, expected at least {min_tests}. A run "
            "that executes nothing reports success, so a green result without "
            "this floor does not mean the tests ran."
        )
    return result


def render_markdown(t: Tally) -> str:
    lines = [
        f"### JUnit tally: {'passed' if not t.errors else 'FAILED'}",
        "",
        f"{len(t.cases)} test(s): {t.count('passed')} passed, "
        f"{t.count('failed')} failed, {t.count('error')} error, "
        f"{t.count('skipped')} skipped, from {len(t.files)} report file(s).",
        "",
        "| Test | Result | Seconds |",
        "|---|---|---:|",
    ]
    for c in t.cases:
        secs = "" if c.seconds is None else f"{c.seconds:.1f}"
        lines.append(f"| `{c.name}` | {c.outcome} | {secs} |")
    if t.errors:
        lines.append("")
        lines.extend(f"- {e}" for e in t.errors[:50])
    return "\n".join(lines) + "\n"


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--min-tests", type=int, default=1)
    parser.add_argument("--min-file", action="append", default=[], metavar="FILE=N")
    parser.add_argument("--json", dest="json_path")
    parser.add_argument("--expectations")
    parser.add_argument("--leg")
    parser.add_argument("paths", nargs="*")
    try:
        args = parser.parse_args(argv)
    except SystemExit as e:
        return 64 if e.code else 0

    min_per_file: dict[str, int] = {}
    for spec in args.min_file:
        name, sep, count = spec.partition("=")
        if not sep or not name or not count.isdigit():
            print(f"junit_tally: --min-file needs FILE=N, got {spec!r}", file=sys.stderr)
            return 64
        min_per_file[name] = int(count)

    expected_tests, allowed_skips = None, None
    if (args.expectations is None) != (args.leg is None):
        print("junit_tally: --expectations and --leg go together", file=sys.stderr)
        return 64
    if args.expectations is not None:
        try:
            expected_tests, allowed_skips = read_leg(args.expectations, args.leg)
        except (OSError, ValueError) as e:
            print(
                f'junit_tally: cannot read leg "{args.leg}" of '
                f"{args.expectations}: {e}",
                file=sys.stderr,
            )
            return 64

    t = tally(args.paths, args.min_tests, min_per_file, expected_tests, allowed_skips)
    for name in allowed_skips or {}:
        if any(
            dart_test_name(c.name) == name and c.outcome == "passed" for c in t.cases
        ):
            print(
                f"::warning::{name} is allowlisted as a skip for this leg but ran; "
                "remove it from patrol_expected_tests.json."
            )
    print(
        f"JUnit tally: {len(t.cases)} test(s), {t.count('passed')} passed, "
        f"{t.count('failed')} failed, {t.count('error')} error, "
        f"{t.count('skipped')} skipped ({len(t.files)} report file(s))"
    )
    for c in t.cases:
        print(f"  {c.outcome:7} {c.name}")
    for e in t.errors:
        print("::error::" + e.replace("\n", " "))

    if args.json_path:
        with open(args.json_path, "w", encoding="utf-8") as f:
            json.dump(t.to_json(), f, indent=2)
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as f:
            f.write(render_markdown(t))
    return 1 if t.errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
