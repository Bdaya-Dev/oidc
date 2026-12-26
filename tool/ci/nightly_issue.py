"""Keeps one tracking issue for the nightly full run of tests.yaml.

A failed nightly opens the issue, or comments on the open one. The next
green nightly comments and closes it. The issue is found by its label and
exact title, so reruns and repeated failures never open a second one.

Run by .github/workflows/nightly_report.yaml (workflow_run of tests.yaml):
    nightly_issue.py
Environment: GH_TOKEN (issues: write), GITHUB_REPOSITORY, GITHUB_API_URL,
CONCLUSION, RUN_URL, SHA (the finished nightly's conclusion, page and commit).

Prints a JSON summary of what it did. Exits 1 on any API error, so a broken
report is a red job rather than a silent one.
"""

import json
import os
import sys
import urllib.parse
import urllib.request

LABEL = "ci:nightly-failure"
TITLE = "The nightly full CI run is failing"
LABEL_COLOR = "b60205"


def api(method, url, token, body=None):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(url, data=data, method=method, headers={
        "Accept": "application/vnd.github+json",
        "Authorization": f"Bearer {token}",
        "X-GitHub-Api-Version": "2022-11-28",
        "Content-Type": "application/json",
    })
    with urllib.request.urlopen(req, timeout=30) as r:
        raw = r.read()
    return json.loads(raw) if raw else None


def find_issue(call, base):
    """The open tracking issue, oldest first if there are several, or None."""
    q = urllib.parse.urlencode({"state": "open", "labels": LABEL, "per_page": 100,
                                "sort": "created", "direction": "asc"})
    issues = call("GET", f"{base}/issues?{q}")
    for issue in issues:
        if "pull_request" not in issue and issue.get("title") == TITLE:
            return issue
    return None


def ensure_label(call, base):
    try:
        call("GET", f"{base}/labels/{urllib.parse.quote(LABEL, safe='')}")
    except urllib.error.HTTPError as e:
        if e.code != 404:
            raise
        call("POST", f"{base}/labels", {"name": LABEL, "color": LABEL_COLOR,
                                        "description": "The nightly full run of tests.yaml failed"})


def report(call, base, conclusion, run_url, sha):
    """What was done, as a dict. `call(method, url, body=None)` -> JSON."""
    issue = find_issue(call, base)
    if conclusion == "success":
        if issue is None:
            return {"action": "none", "conclusion": conclusion}
        call("POST", f"{base}/issues/{issue['number']}/comments",
             {"body": f"The nightly passed at {sha}: {run_url}\n\nClosing."})
        call("PATCH", f"{base}/issues/{issue['number']}", {"state": "closed", "state_reason": "completed"})
        return {"action": "closed", "issue": issue["number"], "conclusion": conclusion}
    line = (f"The nightly ended `{conclusion}` at {sha}: {run_url}\n\n"
            "The run's `job-selection-escapes` artifact lists each failed E2E job that no change "
            "since the last green nightly would have selected: a wrong selection rule, or drift "
            "in the floating toolchain.")
    if issue is not None:
        call("POST", f"{base}/issues/{issue['number']}/comments", {"body": line})
        return {"action": "commented", "issue": issue["number"], "conclusion": conclusion}
    ensure_label(call, base)
    created = call("POST", f"{base}/issues", {"title": TITLE, "labels": [LABEL], "body": line +
                                              "\n\nThe next green nightly closes this issue."})
    return {"action": "opened", "issue": created["number"], "conclusion": conclusion}


def main():
    token = os.environ.get("GH_TOKEN", "")
    repo = os.environ.get("GITHUB_REPOSITORY", "")
    conclusion = os.environ.get("CONCLUSION", "")
    if not token or not repo or not conclusion:
        print("::error::nightly_issue: GH_TOKEN, GITHUB_REPOSITORY and CONCLUSION are required")
        return 1
    base = f"{os.environ.get('GITHUB_API_URL', 'https://api.github.com')}/repos/{repo}"

    def call(method, url, body=None):
        return api(method, url, token, body)
    try:
        result = report(call, base, conclusion, os.environ.get("RUN_URL", ""), os.environ.get("SHA", ""))
    except Exception as e:  # noqa: BLE001 - reported, and the job fails
        print(f"::error::nightly_issue: {type(e).__name__}: {e}")
        return 1
    print(json.dumps(result, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
