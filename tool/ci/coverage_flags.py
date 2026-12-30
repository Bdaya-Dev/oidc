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
state exits 1. Every SF: path must already be
repository-relative, as tool/ci/relativize_lcov.py leaves it in the job that
produced it; an absolute one exits 1, since Codecov could not map it to a file.
Patrol's web report counts lines no other platform does (doc comments,
signatures), so in a file another report has, web keeps only that report's
lines and no branches; a line another report has only as a branch is kept
when it ran. Files only web has stay whole and are named in the summary.
Prints a JSON summary.
"""

import glob
import json
import os
import sys

# Group -> file name prefixes of its jobs' *-coverage.info artifacts.
# darwin-coordinator (apple) produces none.
PREFIXES = {
    "android": ["android-"],
    "apple": ["ios-", "macos-"],
    "linux": ["linux-"],
    "windows": ["windows-"],
    "web": ["web-"],
}


def count_records(lines):
    records = 0
    for line in lines:
        if line.startswith("SF:"):
            path = line[3:].strip()
            if path.startswith("/") or path[1:2] == ":" or "\\" in path or ".." in path.split("/"):
                raise ValueError(f"SF:{path} is not repository-relative")
            records += 1
    return records


def counted_lines(lines, counted, branched):
    """Adds the line numbers of each record's DA entries to counted[its SF
    path], and of its BRDA entries to branched[its SF path]."""
    path = None
    for line in lines:
        if line.startswith("SF:"):
            path = line[3:].strip()
        elif line.startswith(("DA:", "BRDA:")):
            key, _, value = line.strip().partition(":")
            into = counted if key == "DA" else branched
            into.setdefault(path, set()).add(value.split(",")[0])


def keep_counted(lines, counted, branched):
    """In records of files `counted` has, only the lines it has, and no
    branches: Codecov makes a line of every branch entry, and turns a line
    that ran into a partial one for a branch of the compiled JavaScript."""
    out, keep, found, hit = [], None, 0, 0
    for line in lines:
        key, _, value = line.strip().partition(":")
        if key == "SF":
            keep, found, hit = counted.get(value), 0, 0
            branches = branched.get(value, set())
        elif keep is not None:
            if key in ("BRDA", "BRF", "BRH"):
                continue
            if key == "DA":
                number, hits = value.split(",")[:2]
                if number not in keep and (number not in branches or hits == "0"):
                    continue
                found, hit = found + 1, hit + (hits != "0")
            elif key == "LF":
                line = f"LF:{found}\n"
            elif key == "LH":
                line = f"LH:{hit}\n"
        out.append(line)
    return out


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
            for p in prefixes:
                if not any(os.path.basename(f).startswith(p) for f in files):
                    errors.append(f"{group} ran, but there is no {p}*coverage.info")
            sources[group] = files
        elif files:
            errors.append(f"{group} did not run, but {', '.join(map(os.path.basename, files))} exist")
    counted, branched, web_only = {}, {}, []
    for flag, files in sources.items():  # web is last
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
        if flag == "web":
            paths = {l[3:].strip() for l in lines if l.startswith("SF:")}
            web_only = sorted(paths - counted.keys())
            lines = keep_counted(lines, counted, branched)
        else:
            counted_lines(lines, counted, branched)
        with open(os.path.join(out, flag + ".info"), "w", encoding="utf-8") as fh:
            fh.writelines(lines)
        summary[flag] = per_file
    print(json.dumps({"flags": summary, "errors": errors, "web_only": web_only}, indent=2, sort_keys=True))
    step_summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if step_summary and web_only:
        with open(step_summary, "a", encoding="utf-8") as fh:
            fh.write("Files only the web coverage report has:\n\n" + "".join(f"- {p}\n" for p in web_only))
    for e in errors:
        print(f"::error::coverage: {e}")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
