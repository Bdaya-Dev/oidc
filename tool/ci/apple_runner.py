#!/usr/bin/env python3
"""Decides whether a run's Apple jobs go to the self-hosted Mac.

Writes `self_hosted=true|false` to $GITHUB_OUTPUT. The answer is hosted unless
one of these holds:

* a pull request from a branch of this repo, not Dependabot's, that carries the
  ci:self-hosted-mac label;
* a merge group whose every PR is from a branch of this repo and not
  Dependabot's, unless the repo variable OIDC_QUEUE_APPLE_RUNNER is `hosted`.

Anything it can't establish is hosted. The merge queue accepts fork PRs, so the
merge_group event alone says nothing about whose code a group holds.
"""

import json
import os
import re
import subprocess

LABEL = "ci:self-hosted-mac"
DEPENDABOT = "dependabot[bot]"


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


def decide(env, subjects, pull):
    """Returns (self_hosted, reason)."""
    event = env["EVENT_NAME"]
    if event == "pull_request":
        return pull_request(env)
    if event != "merge_group":
        return False, f"{event} runs are hosted"
    try:
        return merge_group(env, subjects, pull)
    except (OSError, subprocess.CalledProcessError, KeyError, ValueError) as e:
        print(f"::warning::could not check the merge group: {e!r}")
        return False, "the merge group could not be checked"


def output(*args):
    return subprocess.run(args, check=True, capture_output=True,
                          encoding="utf-8").stdout


def main():
    env = os.environ

    def subjects():
        base = env["MG_BASE_REF"].removeprefix("refs/heads/")
        # Everything not yet on the base branch: with queue entries ahead of
        # this one, the group's own base_sha would leave their PRs out.
        return output("git", "log", "--format=%s",
                      f"origin/{base}..{env['MG_HEAD']}").splitlines()

    def pull(number):
        return json.loads(output("gh", "api", f"repos/{env['REPO']}/pulls/{number}"))

    self_hosted, reason = decide(env, subjects, pull)
    print(f"Apple jobs: {'self-hosted' if self_hosted else 'hosted'} ({reason})")
    with open(env["GITHUB_OUTPUT"], "a", encoding="utf-8") as f:
        f.write(f"self_hosted={'true' if self_hosted else 'false'}\n")


if __name__ == "__main__":
    main()
