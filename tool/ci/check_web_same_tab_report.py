#!/usr/bin/env python3
"""Gate on the JSON report of tool/web_same_tab (Playwright's json reporter).

Every case must have passed, once, in every project: a case that was skipped,
renamed, deleted or filtered out fails as much as a failed one.

Usage: check_web_same_tab_report.py <results.json>
"""

import json
import sys

PROJECTS = ("oidc", "oidc_web_core")
CASES = (
    "sign-in returns to the app, signed in",
    "a second load keeps the session",
    "sign-out returns with nobody signed in and nothing stored",
    "an error from the provider reaches the app",
    "an answer with a state the app didn't issue signs nobody in",
    "coming back without finishing leaves nobody signed in",
)


def _specs(suites):
    for suite in suites:
        yield from suite.get("specs", [])
        yield from _specs(suite.get("suites", []))


def problems(report):
    """What is wrong with [report]; empty when every case passed."""
    found = [
        f"the run reported an error: {error.get('message')}"
        for error in report.get("errors", [])
    ]
    results = {}
    for spec in _specs(report.get("suites", [])):
        for test in spec.get("tests", []):
            key = (test.get("projectName"), spec.get("title"))
            results.setdefault(key, []).extend(
                result.get("status") for result in test.get("results", [])
            )
    expected = {(project, case) for project in PROJECTS for case in CASES}
    for key in sorted(expected | set(results)):
        name = f"[{key[0]}] {key[1]}"
        if key not in expected:
            found.append(f"{name}: not listed in {__file__}")
        elif results.get(key) != ["passed"]:
            found.append(f"{name}: results {results.get(key)}, not one pass")
    return found


def main(argv):
    with open(argv[1], encoding="utf-8") as report:
        found = problems(json.load(report))
    for problem in found:
        print(f"::error::{problem}")
    if not found:
        print(f"{len(PROJECTS) * len(CASES)} same-tab cases passed.")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
