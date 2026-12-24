#!/usr/bin/env python3
"""Fails a CI job whose test reports do not show that every suite ran and passed.

Usage:
  check_test_reports.py --reports PATTERN [--reports PATTERN]...
      (--package DIR... | --melos-script NAME)... [--root DIR]

PATTERN is a glob relative to --root (default: the current directory).
`{package}` in it is replaced by each expected package, a directory under
packages/ (`oidc_core`, `oidc/example`). --melos-script adds the packages that
`melos list` returns for that script's packageFilters, read from the root
pubspec.yaml (needs PyYAML, and melos on PATH).

A report is package:test's JSON reporter output (*.json, as written by
`--file-reporter json:`) or JUnit XML (*.xml). The check fails when an expected
package has no report matching a pattern, a report cannot be parsed or has no
executed test (skipped and hidden tests do not count), or a report records a
failure, an error or a run that did not finish successfully. It also fails when
a package that is not expected has a report matching a `{package}` pattern.
"""

from __future__ import annotations

import argparse
import collections
import glob
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ElementTree

Count = collections.namedtuple("Count", "path executed skipped")

# packageFilters key -> the `melos list` option that applies it.
FILTER_OPTIONS = {"scope": "--scope", "ignore": "--ignore", "dirExists": "--dir-exists"}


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


def find(root, pattern: str) -> list[str]:
    """Files matching the glob, relative to root, with forward slashes."""
    # Not glob's root_dir=: a Mac's /usr/bin/python3 is 3.9.
    return sorted(
        os.path.relpath(match, root).replace("\\", "/") for match in
        glob.glob(os.path.join(glob.escape(str(root)), pattern), recursive=True))


def unexpected(root, packages: list[str], pattern: str) -> list[str]:
    """Problems for reports of packages that the pattern should not have."""
    if "{package}" not in pattern:
        return []
    before, after = pattern.split("{package}", 1)
    shape = re.compile(re.escape(before) + r"(.+?)/" + re.escape(after.lstrip("/"))
                       .replace(r"\*", "[^/]*"))
    problems = []
    # packages/<name> and one level down, such as packages/oidc/example.
    for depth in ("*", "*/*"):
        for path in find(root, pattern.replace("{package}", depth)):
            match = shape.fullmatch(path)
            if match and match[1] not in packages:
                problems.append(f"{match[1]}: has a report but is not an expected "
                                f"package ({path})")
    return sorted(set(problems))


def check(root, packages: list[str], patterns: list[str]):
    """Returns (problems, counts) for the reports the patterns match."""
    root = pathlib.Path(root)
    if not packages:
        return ["no expected packages"], []
    problems: list[str] = []
    counts: list[Count] = []
    seen: set[str] = set()
    for pattern in patterns:
        problems.extend(unexpected(root, packages, pattern))
    for package in packages:
        for pattern in patterns:
            wanted = pattern.replace("{package}", package)
            matches = find(root, wanted)
            if not matches:
                problems.append(f"{package}: no report matches {wanted}")
            for path in matches:
                if path in seen:
                    continue
                seen.add(path)
                reader = {".json": read_dart_json, ".xml": read_junit}.get(
                    pathlib.Path(path).suffix)
                if reader is None:
                    problems.append(f"{path}: not a .json or .xml report")
                    continue
                try:
                    text = (root / path).read_text(encoding="utf-8")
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


def run_melos(arguments: list[str], cwd) -> tuple[int, str]:
    melos = shutil.which("melos")
    if melos is None:
        raise ValueError("melos is not on PATH")
    done = subprocess.run([melos, *arguments], cwd=cwd, stdout=subprocess.PIPE,
                          encoding="utf-8", timeout=300)
    return done.returncode, done.stdout


def melos_packages(root, script: str, run=run_melos) -> list[str]:
    """The packages/ directories melos selects for a script's packageFilters."""
    import yaml  # Only this mode needs it.

    root = pathlib.Path(root).resolve()
    pubspec = yaml.safe_load((root / "pubspec.yaml").read_text(encoding="utf-8"))
    scripts = pubspec["melos"]["scripts"]
    if script not in scripts:
        raise ValueError(f"no melos script '{script}'")

    arguments = ["list", "--json"]
    for key, value in scripts[script].get("packageFilters", {}).items():
        if key == "flutter":
            arguments.append("--flutter" if value else "--no-flutter")
        elif key in FILTER_OPTIONS:
            values = value if isinstance(value, list) else [value]
            arguments.extend(f"{FILTER_OPTIONS[key]}={v}" for v in values)
        else:
            raise ValueError(f"unsupported packageFilters in '{script}': {key}")

    status, output = run(arguments, root)
    if status != 0:
        raise ValueError(f"melos {' '.join(arguments)} exited {status}")
    return sorted(
        os.path.relpath(package["location"], root / "packages").replace("\\", "/")
        for package in json.loads(output))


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
