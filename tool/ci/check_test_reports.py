#!/usr/bin/env python3
"""Fails a CI job whose test reports do not show that every suite ran and passed.

Usage:
  check_test_reports.py --reports PATTERN [--reports PATTERN]...
      (--package DIR... | --melos-script NAME)... [--root DIR]

PATTERN is a glob relative to --root (default: the current directory).
`{package}` in it is replaced by each expected package, a directory under
packages/ (`oidc_core`, `oidc/example`). --melos-script adds the packages that
melos script's packageFilters select, read from the root pubspec.yaml (needs
PyYAML).

A report is package:test's JSON reporter output (*.json, as written by
`--file-reporter json:`) or JUnit XML (*.xml). The check fails when an expected
package has no report matching a pattern, a report cannot be parsed or has no
executed test (skipped and hidden tests do not count), or a report records a
failure, an error or a run that did not finish successfully.
"""

from __future__ import annotations

import argparse
import collections
import fnmatch
import glob
import json
import os
import pathlib
import sys
import xml.etree.ElementTree as ElementTree

Count = collections.namedtuple("Count", "path executed skipped")

SUPPORTED_FILTERS = {"scope", "ignore", "flutter", "dirExists"}


def read_dart_json(text: str) -> tuple[int, int, list[str]]:
    executed = skipped = 0
    problems: list[str] = []
    running: dict[int, str] = {}
    done = None
    for number, line in enumerate(text.splitlines(), 1):
        if not line.strip():
            continue
        try:
            event = json.loads(line)
            kind = event["type"]
            if kind == "testStart":
                running[event["test"]["id"]] = event["test"]["name"]
            elif kind == "testDone":
                name = running.pop(event["testID"], f"test {event['testID']}")
                if event["result"] != "success":
                    problems.append(f"{event['result']} in '{name}'")
                elif event["skipped"]:
                    skipped += 1
                elif not event["hidden"]:
                    executed += 1
            elif kind == "done":
                done = event
        except (ValueError, KeyError, TypeError):
            problems.append(f"line {number} is not JSON reporter output")
    for name in running.values():
        problems.append(f"'{name}' never finished")
    if done is None:
        problems.append("no done event: the run did not finish")
    elif done.get("success") is not True:
        problems.append(f"the run ended with success={done.get('success')}")
    return executed, skipped, problems


def read_junit(text: str) -> tuple[int, int, list[str]]:
    try:
        root = ElementTree.fromstring(text)
    except ElementTree.ParseError as error:
        return 0, 0, [f"not XML: {error}"]
    executed = skipped = 0
    problems: list[str] = []
    for case in root.iter("testcase"):
        for kind in ("failure", "error"):
            if case.find(kind) is not None:
                problems.append(f"{kind} in '{case.get('name')}'")
        if case.find("skipped") is None:
            executed += 1
        else:
            skipped += 1
    for suite in root.iter("testsuite"):
        for attribute in ("failures", "errors"):
            value = suite.get(attribute, "0")
            if value != "0":
                problems.append(f"suite '{suite.get('name')}' has {attribute}={value}")
    return executed, skipped, problems


def check(root, packages: list[str], patterns: list[str]):
    """Returns (problems, counts) for the reports the patterns match."""
    root = pathlib.Path(root)
    if not packages:
        return ["no expected packages"], []
    problems: list[str] = []
    counts: list[Count] = []
    seen: set[str] = set()
    for package in packages:
        for pattern in patterns:
            wanted = pattern.replace("{package}", package)
            # Not glob's root_dir=: a Mac's /usr/bin/python3 is 3.9.
            matches = sorted(
                os.path.relpath(match, root) for match in
                glob.glob(os.path.join(glob.escape(str(root)), wanted), recursive=True))
            if not matches:
                problems.append(f"{package}: no report matches {wanted}")
            for match in matches:
                if match in seen:
                    continue
                seen.add(match)
                path = match.replace("\\", "/")
                reader = {".json": read_dart_json, ".xml": read_junit}.get(
                    pathlib.Path(match).suffix)
                if reader is None:
                    problems.append(f"{path}: not a .json or .xml report")
                    continue
                try:
                    text = (root / match).read_text(encoding="utf-8")
                except (OSError, UnicodeDecodeError) as error:
                    problems.append(f"{path}: cannot be read: {error}")
                    continue
                executed, skipped, found = reader(text)
                counts.append(Count(path, executed, skipped))
                problems.extend(f"{path}: {problem}" for problem in found)
                if executed == 0:
                    problems.append(f"{path}: 0 tests executed")
    return problems, counts


def as_list(value) -> list:
    return value if isinstance(value, list) else [value]


def melos_packages(root, script: str) -> list[str]:
    """The packages/ directories that a melos script's packageFilters select."""
    import yaml  # Only this mode needs it.

    root = pathlib.Path(root)

    def load(path):
        return yaml.safe_load(path.read_text(encoding="utf-8"))

    pubspec = load(root / "pubspec.yaml")
    scripts = pubspec["melos"]["scripts"]
    if script not in scripts:
        raise ValueError(f"no melos script '{script}'")
    filters = scripts[script].get("packageFilters", {})
    unknown = set(filters) - SUPPORTED_FILTERS
    if unknown:
        raise ValueError(f"unsupported packageFilters in '{script}': {sorted(unknown)}")

    selected = []
    for entry in pubspec["workspace"]:
        directory = root / entry
        package = load(directory / "pubspec.yaml")
        name = package["name"]

        def matches(key):
            return any(fnmatch.fnmatchcase(name, g) for g in as_list(filters[key]))

        if "scope" in filters and not matches("scope"):
            continue
        if "ignore" in filters and matches("ignore"):
            continue
        if "flutter" in filters:
            is_flutter = "flutter" in (package.get("dependencies") or {})
            if is_flutter != filters["flutter"]:
                continue
        if "dirExists" in filters and not all(
                (directory / d).is_dir() for d in as_list(filters["dirExists"])):
            continue
        selected.append(entry.removeprefix("packages/"))
    return sorted(selected)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", default=".")
    parser.add_argument("--reports", action="append", required=True)
    parser.add_argument("--package", action="extend", nargs="+", default=[])
    parser.add_argument("--melos-script", action="append", default=[])
    args = parser.parse_args(argv)

    packages = list(args.package)
    for script in args.melos_script:
        selected = melos_packages(args.root, script)
        if not selected:
            print(f"::error::melos script '{script}' selects no package")
            return 1
        packages.extend(selected)
    packages = list(dict.fromkeys(packages))

    problems, counts = check(args.root, packages, args.reports)
    for count in counts:
        print(f"{count.path}: {count.executed} executed, {count.skipped} skipped")
    for problem in problems:
        print(f"::error::{problem}")
    print(f"{len(counts)} report(s), {sum(c.executed for c in counts)} test(s) "
          f"executed, {len(problems)} problem(s); expected: {' '.join(packages)}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
