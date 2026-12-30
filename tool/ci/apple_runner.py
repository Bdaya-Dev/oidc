#!/usr/bin/env python3
"""Decides whether a run's Apple jobs go to the self-hosted Mac.

Writes `self_hosted=true|false` (ios) and
`macos_self_hosted=true|false` (macos) to $GITHUB_OUTPUT. The answer is hosted
unless one of these holds:

* a pull request from a branch of this repo, not Dependabot's, that carries the
  ci:self-hosted-mac label;
* a merge group whose every PR is from a branch of this repo and not
  Dependabot's, unless the repo variable OIDC_QUEUE_APPLE_RUNNER is `hosted`.

A merge group that changes NATIVE_MACOS_PATHS keeps `macos` hosted: the Mac
signs in over loopback and keeps tokens in memory, so only the hosted job runs
the native sheet and the keychain.

Anything it can't establish is hosted. The merge queue accepts fork PRs, so the
merge_group event alone says nothing about whose code a group holds.
"""

import json
import os
import re
import subprocess
import sys

LABEL = "ci:self-hosted-mac"
DEPENDABOT = "dependabot[bot]"
# What the native macOS sign-in (ASWebAuthenticationSession) or the storage in
# the keychain depends on; the Mac's run uses neither. A trailing slash matches
# everything below the directory.
# The shared native Dart stays off this list: oidc's nativeBrowserEvents and
# listenToNativeBrowserEvents and user_manager_base.dart's event subscription
# run natively on iOS, which the Mac still runs, and dropping the `macos:`
# option user_manager_base carries over breaks the Mac's loopback run.
NATIVE_MACOS_PATHS = (
    "packages/oidc_darwin/",
    "packages/oidc_platform_interface/",
    "packages/oidc/example/macos/",
    # The options, redirect URI and queue expectations the native run uses.
    "packages/oidc/example/integration_test/conformance/",
    "packages/oidc/example/integration_test/helpers.dart",
    # The tests of the native session, which only the hosted job runs.
    "packages/oidc/example/integration_test/native_flow_events.dart",
    "packages/oidc/example/integration_test/native_stub_test.dart",
    "packages/oidc/example/integration_test/shared_chain_503.dart",
    "packages/oidc/example/lib/app_state.dart",
    "packages/oidc/example/lib/pages/auth.dart",
    # The default navigation mode and the JSON keys the Swift side decodes.
    "packages/oidc_core/lib/src/models/settings/platform_options.dart",
    "packages/oidc_core/lib/src/models/settings/platform_options.g.dart",
    # The keychain: the example keeps its tokens in memory on the Mac.
    "packages/oidc_default_store/",
    "packages/oidc/example/lib/example_store.dart",
    "packages/oidc/example/lib/host_os_io.dart",
    ".github/workflows/macos_integration.yaml",
)


def pull_request(env):
    if env.get("PR_HEAD_REPO") != env["REPO"]:
        return False, "the PR's head is not a branch of this repo"
    if DEPENDABOT in (env.get("ACTOR"), env.get("PR_AUTHOR")):
        return False, "Dependabot"
    if LABEL not in json.loads(env.get("PR_LABELS") or "[]"):
        return False, f"no {LABEL} label"
    return True, f"labelled {LABEL}"


def merge_group(env, subjects, pull):
    switch = env.get("QUEUE_RUNNER", "")
    if switch == "hosted":
        return False, "OIDC_QUEUE_APPLE_RUNNER is hosted"
    if switch not in ("", "self-hosted"):
        print(f"::warning::OIDC_QUEUE_APPLE_RUNNER is {switch!r}; expected "
              "self-hosted or hosted")
        return False, "unknown OIDC_QUEUE_APPLE_RUNNER"
    commits = subjects()
    if not commits:
        return False, "no commits found in the group"
    for subject in commits:
        # The queue squashes each PR into one commit, titled "<title> (#N)".
        number = re.search(r"\(#(\d+)\)$", subject)
        if not number:
            return False, f"no PR number in {subject!r}"
        number = int(number.group(1))
        info = pull(number)
        if (info["head"]["repo"] or {}).get("full_name") != env["REPO"]:
            return False, f"#{number} is from a fork"
        if info["user"]["login"] == DEPENDABOT:
            return False, f"#{number} is Dependabot's"
    return True, "every PR in the group is from this repo"


def cannot_change_the_sheet(path):
    """Files under a listed directory that the native sign-in sheet ignores.

    A pubspec is not one of them: a dependency or SDK change can break the
    sheet while the loopback run stays green. Nor are Package.swift, the
    podspec or a lock file. Keeping a change that can't reach the sheet hosted
    only makes the group, and every group behind it, wait for a hosted Mac.
    """
    parts = path.split("/")
    if parts[-1] == "LICENSE" or parts[-1].endswith(".md"):
        return True
    # A package's own test/ and example/. The example app of `oidc` is what
    # runs the sheet, so its files are judged by the list alone.
    return (len(parts) > 3 and parts[0] == "packages"
            and parts[2] in ("test", "example")
            and parts[:3] != ["packages", "oidc", "example"])


def touches_native_macos(files):
    return any(
        f.startswith(path) and not cannot_change_the_sheet(f)
        if path.endswith("/") else f == path
        for f in files for path in NATIVE_MACOS_PATHS)


def decide(env, subjects, pull, changed):
    """Returns (self_hosted, macos_self_hosted, reason)."""
    event = env["EVENT_NAME"]
    if event == "pull_request":
        self_hosted, reason = pull_request(env)
        return self_hosted, self_hosted, reason
    if event != "merge_group":
        return False, False, f"{event} runs are hosted"
    try:
        self_hosted, reason = merge_group(env, subjects, pull)
        if not self_hosted:
            return False, False, reason
        files = changed()
        if not files or touches_native_macos(files):
            return True, False, (f"{reason}; macos stays hosted for the native "
                                 "sign-in and the keychain")
        return True, True, reason
    except (OSError, subprocess.CalledProcessError, KeyError, ValueError) as e:
        print(f"::warning::could not check the merge group: {e!r}")
        return False, False, "the merge group could not be checked"


QUEUE_REF = "refs/heads/gh-readonly-queue/main/"
JOBS = {"ios": 0, "macos": 1}


QUEUE_QUERY = """query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) {
    mergeQueue(branch: "main") {
      entries(first: 100) { nodes { headCommit { oid } } }
    }
  }
}"""


def guard(env, job, subjects, pull, changed, queue_heads):
    """Returns (allowed, reason): whether a dispatched run may put [job] on the
    Mac. It is judged as the merge group it claims to be, whatever the run's
    inputs ask for."""
    if not env.get("REF", "").startswith(QUEUE_REF):
        return False, f"{env.get('REF')!r} is not a merge queue ref of main"
    if job not in JOBS:
        return False, f"unknown job {job!r}"
    # The ref's name proves nothing: anything that can create a branch picks it,
    # and writes the commit subjects too. Only GitHub makes queue entries.
    try:
        heads = queue_heads()
    except (OSError, subprocess.CalledProcessError, KeyError, ValueError,
            TypeError) as e:
        return False, f"could not read the merge queue: {e!r}"
    if not env.get("MG_HEAD") or env["MG_HEAD"] not in heads:
        return False, "the commit is not the head of a merge queue entry"
    *allowed, reason = decide(dict(env, EVENT_NAME="merge_group"), subjects,
                              pull, changed)
    return allowed[JOBS[job]], reason


MAC_LABELS = ["self-hosted", "macOS", "ARM64", "bdaya-mac"]
HOSTED = {"ios": "macos-26", "macos": "macos-latest"}


def output(*args):
    return subprocess.run(args, check=True, capture_output=True,
                          encoding="utf-8").stdout


def queue_heads(repo):
    """The head commit of every entry in main's merge queue."""
    owner, name = repo.split("/")
    data = json.loads(output(
        "gh", "api", "graphql", "-f", f"query={QUEUE_QUERY}",
        "-f", f"owner={owner}", "-f", f"name={name}"))
    entries = data["data"]["repository"]["mergeQueue"]["entries"]["nodes"]
    return [e["headCommit"]["oid"] for e in entries if e["headCommit"]]


def main():
    env = os.environ

    # Everything not yet on the base branch: with queue entries ahead of this
    # one, the group's own base_sha would leave their PRs out.
    def group():
        if env.get("JOB"):
            # A dispatched run has no merge_group payload; the guard only
            # accepts queue refs of main.
            return "refs/guard/main", env["MG_HEAD"]
        base = env["MG_BASE_REF"].removeprefix("refs/heads/")
        return f"refs/remotes/origin/{base}", env["MG_HEAD"]

    def subjects():
        base, head = group()
        return output("git", "log", "--format=%s", f"{base}..{head}").splitlines()

    def changed():
        base, head = group()
        # --no-renames: a file moved out of a listed directory still counts.
        return output("git", "diff", "--name-only", "--no-renames",
                      f"{base}...{head}").splitlines()

    def pull(number):
        return json.loads(output("gh", "api", f"repos/{env['REPO']}/pulls/{number}"))

    if env.get("JOB"):
        # Guard mode, inside a dispatched run: the runner is chosen here, not
        # taken from an input.
        job, requested = env["JOB"], env.get("REQUESTED")
        if requested == "hosted":
            runs_on = HOSTED[job]
        elif requested == "self-hosted":
            allowed, reason = guard(env, job, subjects, pull, changed,
                                    lambda: queue_heads(env["REPO"]))
            if not allowed:
                sys.exit(f"::error::refusing the Mac: {reason}")
            runs_on = MAC_LABELS
        else:
            sys.exit(f"::error::unknown runner request {requested!a}")
        print(f"{job}: {requested}")
        with open(env["GITHUB_OUTPUT"], "a", encoding="utf-8") as f:
            f.write(f"runs_on={json.dumps(runs_on)}\n")
        return

    self_hosted, macos, reason = decide(env, subjects, pull, changed)
    where = {True: "self-hosted", False: "hosted"}
    print(f"ios: {where[self_hosted]}; "
          f"macos: {where[macos]} ({reason})")
    with open(env["GITHUB_OUTPUT"], "a", encoding="utf-8") as f:
        f.write(f"self_hosted={'true' if self_hosted else 'false'}\n")
        f.write(f"macos_self_hosted={'true' if macos else 'false'}\n")


if __name__ == "__main__":
    main()
