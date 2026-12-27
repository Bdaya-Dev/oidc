#!/usr/bin/env python3
"""Splits the coverage upload-coverage collects into one lcov file per
Codecov flag, so each E2E job group (and the unit tests) uploads under its
own flag. codecov.yml marks every flag carryforward: on a pull request that
skipped a group, Codecov keeps that group's last report instead of showing
its files as uncovered.

Usage: coverage_flags.py <integration-dir> <unit-lcov> <out-dir>
    E2E_GROUPS (environment): JSON {"android": "true", "apple": "false", ...},
    the `changes` job's group outputs.

For each group that ran, every one of its files must exist and hold at least
one SF: record, and for a group that did not run none may exist; any other
state exits 1. web is the exception: its coverage is best-effort, so it may run
without a file, and then no web.info is written. Every SF: path must already be
repository-relative, as tool/ci/relativize_lcov.py leaves it in the job that
produced it; an absolute one exits 1, since Codecov could not map it to a file.
Prints a JSON summary.
"""

import glob
import json
import os
import sys

# Group -> file name prefixes of its jobs' *-coverage.info artifacts.
# darwin-coordinator and darwin-cocoapods (apple) produce none.
PREFIXES = {
    "android": ["android-"],
    "apple": ["ios-", "macos-"],
    "linux": ["linux-"],
    "windows": ["windows-"],
    "web": ["web-"],
}


# Groups that may run and produce no file.
OPTIONAL = {"web"}


def count_records(lines):
    records = 0
    for line in lines:
        if line.startswith("SF:"):
            path = line[3:].strip()
            if path.startswith("/") or path[1:2] == ":" or "\\" in path or ".." in path.split("/"):
                raise ValueError(f"SF:{path} is not repository-relative")
            records += 1
    return records


def main(argv):
    if len(argv) != 4:
        print(__doc__, file=sys.stderr)
        return 2
    idir, unit, out = argv[1:]
    try:
        groups = json.loads(os.environ.get("E2E_GROUPS", ""))
    except ValueError:
        print("::error::coverage_flags: E2E_GROUPS is not JSON")
        return 1
    if sorted(groups) != sorted(PREFIXES) or not all(v in ("true", "false") for v in groups.values()):
        print(f"::error::coverage_flags: E2E_GROUPS must answer 'true' or 'false' for {sorted(PREFIXES)}")
        return 1
    os.makedirs(out, exist_ok=True)
    summary, errors = {}, []
    sources = {"unit": [unit]}
    for group, prefixes in PREFIXES.items():
        files = sorted(f for p in prefixes for f in glob.glob(os.path.join(idir, p + "*coverage.info")))
        if groups[group] == "true":
            if group in OPTIONAL and not files:
                print(f"::notice::coverage: {group} ran and produced no coverage file")
                continue
            for p in prefixes:
                if not any(os.path.basename(f).startswith(p) for f in files):
                    errors.append(f"{group} ran, but there is no {p}*coverage.info")
            sources[group] = files
        elif files:
            errors.append(f"{group} did not run, but {', '.join(map(os.path.basename, files))} exist")
    for flag, files in sources.items():
        lines, per_file = [], {}
        for f in files:
            try:
                with open(f, encoding="utf-8") as fh:
                    text = fh.readlines()
                records = count_records(text)
            except (OSError, ValueError) as e:
                errors.append(f"{flag}: {os.path.basename(f)}: {e}")
                continue
            if records == 0:
                errors.append(f"{flag}: {os.path.basename(f)} has no SF: records; its job ran no tests")
            if text and not text[-1].endswith("\n"):
                text[-1] += "\n"
            lines += text
            per_file[os.path.basename(f)] = records
        with open(os.path.join(out, flag + ".info"), "w", encoding="utf-8") as fh:
            fh.writelines(lines)
        summary[flag] = per_file
    print(json.dumps({"flags": summary, "errors": errors}, indent=2, sort_keys=True))
    for e in errors:
        print(f"::error::coverage: {e}")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
