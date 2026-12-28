#!/usr/bin/env python3
"""Gate on the JSON report of tool/web_same_tab (Playwright's json reporter).

Every case must have passed, once, in every project: a case that was skipped,
renamed, deleted or filtered out fails as much as a failed one.

Usage: check_web_same_tab_report.py <results.json>
"""

import json
import sys

FLOW_CASES = (
    "sign-in returns to the app, signed in",
    "a second load keeps the session",
    "sign-out returns with nobody signed in and nothing stored",
    "an error from the provider reaches the app",
    "an answer with a state the app didn't issue signs nobody in",
    "coming back without finishing leaves nobody signed in",
)
PAGE_CASES = (
    "relays the whole address and closes once the app says ok",
    "shows the app's error and stays open",
    "ignores what it does not know, in a message and beside it",
    "shows the provider's error at once",
    "shows an error address of another scheme as text",
    "passes a front-channel logout on and keeps a marker",
    "says the tab can be closed when the app does not answer",
    "says so when the browser has no cross-tab messaging",
    "stays on the page for a sign-in in another tab",
    "reads the page even from a script tag above it",
    "works under a strict content security policy",
    "tells the person to go back when the script is missing",
    "tells the person to go back when the script is rewritten",
    "takes its texts from the page's attributes",
    "works without the elements and attributes of the page",
    "speaks on the channels the page names",
    "uses its own texts when the attributes are gone",
)
CASES = {
    "oidc": FLOW_CASES,
    "oidc_web_core": FLOW_CASES,
    "redirect_5x": FLOW_CASES,
    "page": PAGE_CASES,
}
EXPECTED = frozenset(
    (project, case) for project, cases in CASES.items() for case in cases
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
    for key in sorted(EXPECTED | set(results)):
        name = f"[{key[0]}] {key[1]}"
        if key not in EXPECTED:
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
        print(f"{len(EXPECTED)} same-tab and redirect page cases passed.")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
