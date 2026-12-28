"""Keeps one tracking issue for the nightly full run of tests.yaml.

A failed nightly opens the issue, or comments on the open one. The next
green nightly comments and closes it. The issue is found by its label and
exact title, so reruns and repeated failures never open a second one.

An Apple job that GitHub never gave a hosted Mac tested nothing. Such a job is
run again, up to TRIES attempts of the run; a job that ran and failed is never
run again for its own sake. When the tries are used up, the issue says macOS was
not tested instead of only "failing".

Run by .github/workflows/nightly_report.yaml (workflow_run of tests.yaml):
    nightly_issue.py
Environment: GH_TOKEN (issues and actions: write, checks: read),
GITHUB_REPOSITORY, GITHUB_API_URL, RUN_ID, CONCLUSION, RUN_URL, SHA (the
finished nightly's run, conclusion, page and commit).

Prints a JSON summary of what it did. Exits 1 on any API error, so a broken
report is a red job rather than a silent one.
"""

import json
import os
import sys
import time
import urllib.parse
import urllib.request

LABEL = "ci:nightly-failure"
TITLE = "The nightly full CI run is failing"
NO_MACHINE = "macOS not tested: no machine"
NO_MACHINE_TITLE = f"The nightly full CI run: {NO_MACHINE}"
LABEL_COLOR = "b60205"

# Attempts of the nightly run, the first one included.
TRIES = 5
POLL_S = 60
# Below the report job's own limit.
TIMEOUT_S = 345 * 60
# GitHub's annotation on a job that no hosted runner took (also in ci_gate.sh).
NOT_ACQUIRED = ("The job was not acquired by Runner of type hosted even after "
                "multiple attempts")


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


def read(call, url, sleep):
    """A GET, tried a few times: a rerun can be waited on for hours."""
    for attempt in range(1, 6):
        try:
            return call("GET", url)
        except OSError:
            if attempt == 5:
                raise
            sleep(30 * attempt)


def apple(job):
    """`ios` and `macos`, their matrix legs and the jobs they call."""
    return any(job["name"] == j or job["name"].startswith((f"{j} (", f"{j} / "))
               for j in ("ios", "macos"))


def never_started(call, base, job, sleep):
    if not (apple(job) and job.get("conclusion") == "cancelled"
            and not job.get("runner_name") and job.get("steps") == []):
        return False
    notes = read(call, f"{base}/check-runs/{job['id']}/annotations", sleep)
    failures = [n["message"] for n in notes if n.get("annotation_level") == "failure"]
    return bool(failures) and all(m == NOT_ACQUIRED for m in failures)


def jobs_of(call, base, run_id, attempt, sleep):
    jobs, page = [], 1
    while True:
        got = read(call, f"{base}/actions/runs/{run_id}/attempts/{attempt}/jobs"
                         f"?per_page=100&page={page}", sleep)["jobs"]
        jobs += got
        if len(got) < 100:
            return jobs
        page += 1


def retry(call, base, run_id, sleep=time.sleep, clock=time.monotonic):
    """Reruns the Apple jobs that never started, until they ran or the tries are
    used up. Returns (the run's last conclusion, the jobs still not started)."""
    url = f"{base}/actions/runs/{run_id}"
    deadline = clock() + TIMEOUT_S
    run = read(call, url, sleep)
    while True:
        attempt = run["run_attempt"]
        if run["conclusion"] == "success":
            return "success", []
        jobs = jobs_of(call, base, run_id, attempt, sleep)
        waiting = [j for j in jobs if never_started(call, base, j, sleep)]
        names = [j["name"] for j in waiting]
        if not waiting or attempt >= TRIES:
            return run["conclusion"], names
        # "Failed jobs" includes every job that ran and failed, so it is asked
        # for only when there is none. ci-gate is the verdict, not a test.
        ran = [j for j in jobs if j not in waiting and j["name"] != "ci-gate"
               and j.get("conclusion") not in ("success", "skipped")]
        print(f"attempt {attempt}: no machine for {', '.join(names)}; rerunning")
        if ran:
            call("POST", f"{base}/actions/jobs/{waiting[0]['id']}/rerun")
        else:
            call("POST", f"{url}/rerun-failed-jobs")
        while True:
            if clock() >= deadline:
                raise TimeoutError(f"attempt {attempt + 1} did not finish in time")
            sleep(POLL_S)
            run = read(call, url, sleep)
            if run["run_attempt"] > attempt and run["status"] == "completed":
                break


def only_no_machine(call, base, run_id, attempt, names, sleep=time.sleep):
    """Whether nothing but the missing machine made the run red."""
    return all(j["name"] in names or j["name"] == "ci-gate"
               or j.get("conclusion") in ("success", "skipped")
               for j in jobs_of(call, base, run_id, attempt, sleep))


def find_issue(call, base):
    """The open tracking issue, oldest first if there are several, or None."""
    q = urllib.parse.urlencode({"state": "open", "labels": LABEL, "per_page": 100,
                                "sort": "created", "direction": "asc"})
    issues = call("GET", f"{base}/issues?{q}")
    for issue in issues:
        if "pull_request" not in issue and issue.get("title") in (TITLE, NO_MACHINE_TITLE):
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


def report(call, base, conclusion, run_url, sha, no_machine=(), only=False):
    """What was done, as a dict. `call(method, url, body=None)` -> JSON.
    [no_machine] names the Apple jobs that never got a machine, and [only] says
    that nothing else failed."""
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
    title = TITLE
    if no_machine:
        missing = f"{NO_MACHINE} ({', '.join(no_machine)}, after {TRIES} tries)."
        if only:
            title = NO_MACHINE_TITLE
            line = f"{missing}\n\nThe nightly ended `{conclusion}` at {sha}: {run_url}"
        else:
            line = f"{missing}\n\n{line}"
    if issue is not None:
        call("POST", f"{base}/issues/{issue['number']}/comments", {"body": line})
        if issue["title"] != title:
            call("PATCH", f"{base}/issues/{issue['number']}", {"title": title})
        return {"action": "commented", "issue": issue["number"], "conclusion": conclusion}
    ensure_label(call, base)
    created = call("POST", f"{base}/issues", {"title": title, "labels": [LABEL], "body": line +
                                              "\n\nThe next green nightly closes this issue."})
    return {"action": "opened", "issue": created["number"], "conclusion": conclusion}


def main():
    token = os.environ.get("GH_TOKEN", "")
    repo = os.environ.get("GITHUB_REPOSITORY", "")
    conclusion = os.environ.get("CONCLUSION", "")
    run_id = os.environ.get("RUN_ID", "")
    if not token or not repo or not conclusion or not run_id:
        print("::error::nightly_issue: GH_TOKEN, GITHUB_REPOSITORY, RUN_ID and CONCLUSION "
              "are required")
        return 1
    base = f"{os.environ.get('GITHUB_API_URL', 'https://api.github.com')}/repos/{repo}"

    def call(method, url, body=None):
        return api(method, url, token, body)
    try:
        names, only, code = [], False, 0
        if conclusion != "success":
            try:
                conclusion, names = retry(call, base, run_id)
                if names:
                    attempt = read(call, f"{base}/actions/runs/{run_id}", time.sleep)["run_attempt"]
                    only = only_no_machine(call, base, run_id, attempt, names)
            except Exception as e:  # noqa: BLE001 - the failure is still reported
                # The failure is still reported below, and the job fails.
                print(f"::error::nightly_issue: rerun: {type(e).__name__}: {e}")
                names, only, code = [], False, 1
        result = report(call, base, conclusion, os.environ.get("RUN_URL", ""),
                        os.environ.get("SHA", ""), names, only)
    except Exception as e:  # noqa: BLE001 - reported, and the job fails
        print(f"::error::nightly_issue: {type(e).__name__}: {e}")
        return 1
    print(json.dumps(result, sort_keys=True))
    return code


if __name__ == "__main__":
    sys.exit(main())
