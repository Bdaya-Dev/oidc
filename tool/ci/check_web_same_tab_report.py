#!/usr/bin/env python3
"""Gate on the JSON report of tool/web_same_tab (Playwright's json reporter).

Every case must have passed, once, in each of its projects: a case that was
skipped, renamed, deleted or filtered out fails as much as a failed one.

Usage: check_web_same_tab_report.py <results.json>
"""

import json
import sys

SAME_TAB = (
    "sign-in returns to the app, signed in",
    "a second load keeps the session",
    "sign-out returns with nobody signed in and nothing stored",
    "a logout by the provider while the app is closed ends the session",
    "a logout by the provider while the app runs ends the session",
    "a logout by another provider changes nothing",
    "an error from the provider reaches the app",
    "a cancelled second sign-in keeps the earlier session",
    "signing in to another account replaces the user",
    "an answer with a state the app didn't issue signs nobody in",
    "coming back without finishing leaves nobody signed in",
    "going back after a Cancel and finishing signs in",
    "finishing after a Cancel and a sign-out signs nobody in",
    "finishing a second time returns to the app",
    "finishing after a Cancel and another sign-in changes nothing",
    "a sign-in that works ends one that is open in a popup",
    "an older sign-in that finishes late leaves a newer popup open",
    "a sign-in without a page leaves a popup open",
    "finishing a sign-out after a newer sign-in signs nobody out",
    "a Cancel in a new tab is reported once when that tab is slow",
    "a Cancel in a new tab is reported once when its message is lost",
    "a sign-in works after the tab of the one before was closed",
    "a new tab whose sign-in page takes its time signs in",
    "a new tab that only a later page separates signs in",
    "an app that separates itself from its tabs signs in",
    "finishing after a minute back in the app signs in at the next start",
    "a new tab closes itself when the app stores its requests elsewhere",
)
# The page of an earlier version, which apps may keep, stays open in these.
NOT_WITH_AN_OLDER_COPY = (
    "finishing after a Cancel and a sign-out signs nobody in",
    "finishing a second time returns to the app",
    "finishing after a Cancel and another sign-in changes nothing",
    "finishing a sign-out after a newer sign-in signs nobody out",
)
SEVERAL_TABS = (
    "tabs that refresh at the same moment stay signed in",
    "closing a tab while it refreshes lets another one refresh",
    "a tab that hangs keeps nobody from refreshing",
    "signing out in one tab wins over a refresh in another",
    "a tab whose refresh came second uses the session of the first",
)
SESSION = (
    "a session that start-up can't check is kept, and restored later",
    "two refresh calls at the same time send the refresh token once",
)
PAGE = (
    "relays the whole address and closes once the app says ok",
    "shows the app's error and stays open",
    "ignores what it does not know, in a message and beside it",
    "shows the provider's error at once",
    "shows an error address of another scheme as text",
    "passes a front-channel logout on and keeps a marker",
    "says the tab can be closed when the app does not answer",
    "says so when the browser has no cross-tab messaging",
    "stays on the page for a sign-in in another tab",
    "a tab the app opened stays when there is no such request",
    "reads the page even from a script tag above it",
    "works under a strict content security policy",
    "tells the person to go back when the script is missing",
    "tells the person to go back when the script is rewritten",
    "takes its texts from the page's attributes",
    "works without the elements and attributes of the page",
    "speaks on the channels the page names",
    "uses its own texts when the attributes are gone",
)
CASES = (
    *(("oidc", case) for case in SAME_TAB),
    *(("oidc_web_core", case) for case in SAME_TAB),
    *(("redirect_5x", case) for case in SAME_TAB),
    *(
        ("older_copy", case)
        for case in SAME_TAB
        if case not in NOT_WITH_AN_OLDER_COPY
    ),
    *(("tabs", case) for case in SEVERAL_TABS),
    *(("session", case) for case in SESSION),
    *(("page", case) for case in PAGE),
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
    for key in sorted(set(CASES) | set(results)):
        name = f"[{key[0]}] {key[1]}"
        if key not in CASES:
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
        print(f"{len(CASES)} browser cases passed.")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
