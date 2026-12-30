"""Tests which runner the Apple jobs get, and that the workflows use it.

Run: python3 -m unittest tool/ci/test_apple_runner.py
"""

import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import apple_runner  # noqa: E402

WORKFLOWS = os.path.join(HERE, os.pardir, os.pardir, ".github", "workflows")
REPO = "Bdaya-Dev/oidc"
LABEL = "ci:self-hosted-mac"
HOOKS = os.path.join(HERE, "self_hosted_mac", "lib.sh")
# How long a self-hosted job can wait in its job-started hook for another
# repository's job: the hook's CI_LOCK_MAX_WAIT_S default.
LOCK_MAX_WAIT_S = 3600
# Minutes each job may run on the Mac on top of that wait.
RUN_BUDGET_MIN = {"ios": 30, "macos": 30}


def self_hosted_minutes(job):
    """The timeout-minutes a job gets when its condition says self-hosted."""
    return int(re.search(r"&& (\d+) \|\|", job["timeout-minutes"]).group(1))


def needs_of(job):
    needs = job.get("needs", [])
    return [needs] if isinstance(needs, str) else needs


ROOT = os.path.normpath(os.path.join(HERE, os.pardir, os.pardir))
# How Dart code names something macOS-specific.
MACOS_DART = re.compile(
    r"""\.macos\b|\bmacos\s*:|OidcNativeOptionsApple|OidcAppleNavigationMode"""
    r"""|OidcAppleCallbackMode"""
    r"""|Platform\.isMacOS|TargetPlatform\.macOS|['"]macos['"]""")
EXAMPLE = "packages/oidc/example/"
# Files that match MACOS_DART but can't break only the native sheet, and why.
# Everything else that matches must be under NATIVE_MACOS_PATHS.
NOT_NATIVE_ONLY = {
    EXAMPLE + "integration_test/e2e_events/recorder.dart":
        "names the platform in the harness's events; opens no sheet",
    EXAMPLE + "integration_test/e2e_events/schema.dart":
        "lists the platform names an event may carry",
    "packages/oidc_core/lib/src/managers/user_manager_base.dart":
        "iOS runs its native event plumbing; dropping the macos option it "
        "carries over breaks the Mac's loopback run",
    "packages/oidc_cli/lib/src/cli_user_manager.dart":
        "the CLI signs in over loopback only",
    "packages/pointycastle_plus/lib/src/platform_check/native.dart":
        "a crypto platform check",
    "packages/oidc_test_support/lib/src/free_port.dart":
        "reads the OS port range for the packages' unit tests; no app or "
        "integration test depends on it",
    EXAMPLE + "integration_test/app_test.dart":
        "only passes on the options that conformance/ defines",
    EXAMPLE + "integration_test/offline_mode_test.dart":
        "only passes on the options that conformance/ defines",
    EXAMPLE + "integration_test/desktop_shared_port_e2e.dart":
        "opts in to loopbackSystemBrowser, never the native sheet",
    EXAMPLE + "integration_test/desktop_shared_port_test.dart":
        "opts in to loopbackSystemBrowser, never the native sheet",
    EXAMPLE + "integration_test/shared_registration.dart":
        "checks which class is registered, without opening a sheet",
    EXAMPLE + "lib/screenshot_app.dart":
        "the screenshot workflow's entry point, which has no macOS job; it "
        "sets only an iOS option",
}


def macos_dart_files():
    """Shipped and example Dart files that match MACOS_DART."""
    patterns = ["packages/*/lib/**/*.dart", "packages/*/bin/**/*.dart",
                EXAMPLE + "lib/**/*.dart",
                EXAMPLE + "integration_test/**/*.dart"]
    found = set()
    for pattern in patterns:
        for path in glob.glob(os.path.join(ROOT, pattern), recursive=True):
            with open(path, encoding="utf-8") as f:
                if MACOS_DART.search(f.read()):
                    found.add(os.path.relpath(path, ROOT).replace(os.sep, "/"))
    return found


def pr(**over):
    env = {"EVENT_NAME": "pull_request", "REPO": REPO, "ACTOR": "dev",
           "PR_HEAD_REPO": REPO, "PR_AUTHOR": "dev", "PR_LABELS": json.dumps([LABEL])}
    env.update(over)
    return env


def queue(**over):
    env = {"EVENT_NAME": "merge_group", "REPO": REPO, "ACTOR": "dev", "QUEUE_RUNNER": ""}
    env.update(over)
    return env


def pull(head=REPO, author="dev"):
    return {"head": {"repo": None if head is None else {"full_name": head}},
            "user": {"login": author}}


OTHER = ("packages/oidc_core/lib/oidc_core.dart",)


def picks(env, subjects=("fix: a (#1)",), pulls=None, files=OTHER):
    """(self_hosted, macos_self_hosted) for the run."""
    pulls = {1: pull()} if pulls is None else pulls
    return apple_runner.decide(env, lambda: list(subjects), pulls.__getitem__,
                               lambda: list(files))[:2]


def decide(env, subjects=("fix: a (#1)",), pulls=None):
    return picks(env, subjects, pulls)[0]


class PullRequestTest(unittest.TestCase):
    def test_labelled_same_repo_pr_is_self_hosted(self):
        self.assertTrue(decide(pr()))

    def test_unlabelled_pr_is_hosted(self):
        self.assertFalse(decide(pr(PR_LABELS="[]")))
        self.assertFalse(decide(pr(PR_LABELS=json.dumps([LABEL + "-not"]))))

    def test_fork_is_never_self_hosted(self):
        self.assertFalse(decide(pr(PR_HEAD_REPO="someone/oidc")))
        self.assertFalse(decide(pr(PR_HEAD_REPO="")))

    def test_dependabot_is_never_self_hosted(self):
        self.assertFalse(decide(pr(ACTOR="dependabot[bot]")))
        self.assertFalse(decide(pr(PR_AUTHOR="dependabot[bot]")))

    def test_queue_switch_does_not_change_pull_requests(self):
        self.assertTrue(decide(pr(QUEUE_RUNNER="hosted")))


class MergeGroupTest(unittest.TestCase):
    def test_merge_group_is_self_hosted_by_default(self):
        self.assertTrue(decide(queue()))
        self.assertTrue(decide(queue(QUEUE_RUNNER="self-hosted")))

    def test_switch_set_to_hosted(self):
        self.assertFalse(decide(queue(QUEUE_RUNNER="hosted")))

    def test_unknown_switch_value_is_hosted(self):
        self.assertFalse(decide(queue(QUEUE_RUNNER="Hosted ")))

    def test_fork_pr_anywhere_in_the_group_is_hosted(self):
        pulls = {1: pull(), 2: pull(head="someone/oidc")}
        self.assertFalse(decide(queue(), ["a (#2)", "b (#1)"], pulls))
        self.assertFalse(decide(queue(), pulls={1: pull(head=None)}))

    def test_dependabot_pr_is_hosted(self):
        self.assertFalse(decide(queue(), pulls={1: pull(author="dependabot[bot]")}))

    def test_only_the_number_github_appends_counts(self):
        pulls = {1: pull(), 2: pull(head="someone/oidc")}
        self.assertFalse(decide(queue(), ["revert (#1) (#2)"], pulls))

    def test_anything_unknown_is_hosted(self):
        self.assertFalse(decide(queue(), ["no number"]))
        self.assertFalse(decide(queue(), []))
        self.assertFalse(decide(queue(), pulls={}))  # lookup fails


class NativeMacosTest(unittest.TestCase):
    NATIVE = [
        "packages/oidc_darwin/darwin/oidc_darwin/Sources/oidc_darwin/A.swift",
        "packages/oidc_darwin/darwin/oidc_darwin/Package.swift",
        "packages/oidc_darwin/darwin/oidc_darwin.podspec",
        "packages/oidc_darwin/darwin/oidc_darwin/Package.resolved",
        "packages/oidc_darwin/pubspec.yaml",
        "packages/oidc_darwin/pubspec.lock",
        "packages/oidc_platform_interface/pubspec.yaml",
        "packages/oidc/example/macos/Podfile",
        "packages/oidc/example/macos/Podfile.lock",
        "packages/oidc_darwin/pigeons/messages.dart",
        "packages/oidc_platform_interface/lib/src/platform.dart",
        "packages/oidc/example/macos/Runner/AppDelegate.swift",
        "packages/oidc/example/integration_test/conformance/browser.dart",
        "packages/oidc/example/integration_test/conformance/devtools_browser.dart",
        ".github/workflows/macos_integration.yaml",
        "packages/oidc/example/integration_test/conformance/manager.dart",
        "packages/oidc/example/integration_test/conformance/lifecycle.dart",
        "packages/oidc/example/integration_test/helpers.dart",
        # The hosted job alone runs these.
        "packages/oidc/example/integration_test/native_flow_events.dart",
        "packages/oidc/example/integration_test/native_stub_test.dart",
        "packages/oidc/example/integration_test/shared_chain_503.dart",
        "packages/oidc/example/lib/app_state.dart",
        "packages/oidc/example/lib/pages/auth.dart",
        "packages/oidc_core/lib/src/models/settings/platform_options.dart",
        "packages/oidc_core/lib/src/models/settings/platform_options.g.dart",
        # The Mac's run doesn't use the keychain.
        "packages/oidc_default_store/lib/src/oidc_default_store.dart",
        "packages/oidc_default_store/pubspec.yaml",
        "packages/oidc/example/lib/example_store.dart",
        "packages/oidc/example/lib/host_os_io.dart",
    ]

    # Under a listed directory, but nothing the sheet is built from.
    NOT_THE_SHEET = [
        "packages/oidc_default_store/test/a_test.dart",
        "packages/oidc_darwin/README.md",
        "packages/oidc_darwin/CHANGELOG.md",
        "packages/oidc_darwin/LICENSE",
        "packages/oidc_darwin/test/oidc_darwin_test.dart",
        "packages/oidc_darwin/example/lib/main.dart",
        "packages/oidc_darwin/example/pubspec.yaml",
        "packages/oidc_platform_interface/test/a_test.dart",
    ]

    def test_files_the_sheet_ignores_put_macos_on_the_mac(self):
        for path in self.NOT_THE_SHEET:
            with self.subTest(path=path):
                self.assertFalse(apple_runner.touches_native_macos([path]))
                self.assertEqual(picks(queue(), files=[*OTHER, path]),
                                 (True, True))

    def test_darwin_diff_keeps_only_macos_hosted(self):
        for path in self.NATIVE:
            with self.subTest(path=path):
                self.assertEqual(picks(queue(), files=[*OTHER, path]),
                                 (True, False))

    def test_other_diffs_put_macos_on_the_mac(self):
        for path in ["packages/oidc_core/lib/a.dart",
                     "packages/oidc/example/ios/Runner/AppDelegate.swift",
                     "packages/oidc_darwin_other/a.swift",
                     "docs/packages/oidc_darwin/a.md"]:
            with self.subTest(path=path):
                self.assertEqual(picks(queue(), files=[path]), (True, True))

    def test_no_files_keeps_macos_hosted(self):
        self.assertEqual(picks(queue(), files=[]), (True, False))

    def test_an_unreadable_diff_is_hosted(self):
        for error in [subprocess.CalledProcessError(128, ["git", "diff"]),
                      OSError("no git"),
                      UnicodeDecodeError("utf-8", b"\xff", 0, 1, "bad byte")]:
            def fail():
                raise error

            with self.subTest(error=type(error).__name__):
                self.assertEqual(
                    apple_runner.decide(queue(), lambda: ["a (#1)"],
                                        {1: pull()}.__getitem__, fail)[:2],
                    (False, False))

    def test_ios_runs_the_shared_native_dart(self):
        # The premise for leaving that code off NATIVE_MACOS_PATHS.
        path = os.path.join(ROOT, EXAMPLE,
                            "integration_test/conformance/lifecycle.dart")
        with open(path, encoding="utf-8") as f:
            found = re.search(r"const nativeQueuePlatforms = \{([^}]*)\};",
                              f.read())
        self.assertIsNotNone(found)
        self.assertIn("'ios'", found.group(1))

    def test_every_macos_specific_dart_file_is_listed_or_explained(self):
        found = macos_dart_files()
        unlisted = {f for f in found
                    if not apple_runner.touches_native_macos([f])}
        self.assertEqual(unlisted - set(NOT_NATIVE_ONLY), set())
        self.assertEqual(set(NOT_NATIVE_ONLY) - unlisted, set(), "stale entry")

    def test_fork_or_dependabot_is_hosted_whatever_the_diff(self):
        for info in [pull(head="someone/oidc"), pull(author="dependabot[bot]")]:
            for files in [OTHER, [self.NATIVE[0]]]:
                self.assertEqual(picks(queue(), pulls={1: info}, files=files),
                                 (False, False))

    def test_a_labelled_pr_opts_every_job_in(self):
        self.assertEqual(picks(pr(), files=[self.NATIVE[0]]), (True, True))

    def test_the_listed_paths_exist(self):
        root = os.path.join(HERE, os.pardir, os.pardir)
        for path in apple_runner.NATIVE_MACOS_PATHS:
            with self.subTest(path=path):
                self.assertTrue(os.path.exists(os.path.join(root, path)))


def dispatched(job="ios", ref="refs/heads/gh-readonly-queue/main/pr-1-abc",
               pulls=None, files=OTHER, heads=("abc",), **over):
    """Whether a dispatched run may use the Mac."""
    env = {"EVENT_NAME": "workflow_dispatch", "REPO": REPO, "REF": ref,
           "QUEUE_RUNNER": "", "MG_HEAD": "abc", **over}
    pulls = {1: pull()} if pulls is None else pulls
    return apple_runner.guard(env, job, lambda: ["a (#1)"],
                              pulls.__getitem__, lambda: list(files),
                              lambda: list(heads))[0]


class DispatchGuardTest(unittest.TestCase):
    def test_an_eligible_queue_ref_is_allowed(self):
        self.assertTrue(dispatched())
        self.assertTrue(dispatched("macos"))

    def test_only_a_merge_queue_ref_of_main(self):
        for ref in ["refs/heads/main", "refs/heads/feature",
                    "refs/heads/gh-readonly-queue/dev/pr-1-abc",
                    "refs/tags/gh-readonly-queue/main/pr-1-abc",
                    "refs/heads/x/gh-readonly-queue/main/pr-1-abc",
                    "refs/heads/gh-readonly-queue/mainx/pr-1-abc", ""]:
            with self.subTest(ref=ref):
                self.assertFalse(dispatched(ref=ref))

    def test_a_branch_merely_named_like_a_queue_ref_is_refused(self):
        # Anything that can create a branch can choose its name and its commit
        # subjects; only GitHub makes queue entries.
        self.assertFalse(dispatched(heads=()))
        self.assertFalse(dispatched(heads=("other",)))
        # The whole commit id, not a prefix of one.
        self.assertFalse(dispatched(heads=("abcdef",)))
        self.assertFalse(dispatched(heads=("ab",)))
        self.assertFalse(dispatched(MG_HEAD=""))

    def test_an_unreadable_queue_is_refused(self):
        def fail():
            raise OSError("api down")

        env = {"REPO": REPO, "REF": "refs/heads/gh-readonly-queue/main/x",
               "MG_HEAD": "abc"}
        self.assertFalse(apple_runner.guard(
            env, "ios", lambda: ["a (#1)"], {1: pull()}.__getitem__,
            lambda: list(OTHER), fail)[0])

    def test_fork_and_dependabot_are_refused(self):
        self.assertFalse(dispatched(pulls={1: pull(head="someone/oidc")}))
        self.assertFalse(dispatched(pulls={1: pull(author="dependabot[bot]")}))
        self.assertFalse(dispatched(pulls={}))

    def test_switch_and_native_paths(self):
        self.assertFalse(dispatched(QUEUE_RUNNER="hosted"))
        native = ["packages/oidc_darwin/darwin/oidc_darwin.podspec"]
        self.assertTrue(dispatched("ios", files=native))
        self.assertFalse(dispatched("macos", files=native))

    def test_an_unknown_job_is_refused(self):
        self.assertFalse(dispatched("android"))


class GuardMainTest(unittest.TestCase):
    """The guard as the dispatched workflow runs it."""

    def run_guard(self, requested, job="ios", **over):
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "out")
            env = {**os.environ, "EVENT_NAME": "workflow_dispatch",
                   "REPO": REPO, "REF": "refs/heads/main", "JOB": job,
                   "REQUESTED": requested, "GITHUB_OUTPUT": out, **over}
            r = subprocess.run(
                [sys.executable, os.path.join(HERE, "apple_runner.py")],
                env=env, capture_output=True, encoding="utf-8")
            if not os.path.exists(out):
                return r.returncode, ""
            with open(out) as f:
                return r.returncode, f.read()

    def test_hosted_needs_no_permission(self):
        self.assertEqual(self.run_guard("hosted"),
                         (0, 'runs_on="macos-26"\n'))
        self.assertEqual(self.run_guard("hosted", "macos"),
                         (0, 'runs_on="macos-latest"\n'))

    def test_a_refused_mac_request_fails_and_picks_no_runner(self):
        for requested in ["self-hosted", "[\"self-hosted\"]", ""]:
            with self.subTest(requested=requested):
                code, out = self.run_guard(requested)
                self.assertNotEqual(code, 0)
                self.assertEqual(out, "")


def queue_answer(*heads, **over):
    nodes = [{"headCommit": {"oid": h} if h else None} for h in heads]
    answer = {"data": {"repository": {"mergeQueue": {"entries": {"nodes": nodes}}}}}
    return json.dumps(over.get("answer", answer))


# Every answer that names no live head.
NO_HEADS = {
    "empty queue": queue_answer(),
    "null head commit": queue_answer(None),
    "no merge queue": queue_answer(answer={"data": {"repository": {"mergeQueue": None}}}),
    "no repository": queue_answer(answer={"data": {"repository": None}}),
    "errors only": queue_answer(answer={"errors": [{"message": "no"}]}),
    "not JSON": "<html>",
}


class QueueHeadsTest(unittest.TestCase):
    def heads(self, answer):
        def output(*args):
            self.args = args
            return answer

        with mock.patch.object(apple_runner, "output", output):
            return apple_runner.queue_heads(REPO)

    def test_returns_the_entries_head_commits_and_nothing_else(self):
        self.assertEqual(self.heads(queue_answer("aaa", None, "bbb")),
                         ["aaa", "bbb"])

    def test_asks_for_the_head_commits_of_mains_queue(self):
        self.heads(queue_answer())
        query = next(a for a in self.args if a.startswith("query="))
        self.assertIn('mergeQueue(branch: "main")', query)
        self.assertIn("nodes { headCommit { oid } }", query)
        owner, name = REPO.split("/")
        self.assertIn(f"owner={owner}", self.args)
        self.assertIn(f"name={name}", self.args)

    def test_an_answer_without_heads_grants_nothing(self):
        env = {"REPO": REPO, "REF": "refs/heads/gh-readonly-queue/main/x",
               "MG_HEAD": "abc"}
        for name, answer in NO_HEADS.items():
            with self.subTest(name=name):
                self.assertFalse(apple_runner.guard(
                    env, "ios", lambda: ["a (#1)"], {1: pull()}.__getitem__,
                    lambda: list(OTHER), lambda: self.heads(answer))[0])

    def test_a_failed_call_grants_nothing(self):
        def queue():
            raise subprocess.CalledProcessError(1, "gh")

        env = {"REPO": REPO, "REF": "refs/heads/gh-readonly-queue/main/x",
               "MG_HEAD": "abc"}
        self.assertFalse(apple_runner.guard(
            env, "ios", lambda: ["a (#1)"], {1: pull()}.__getitem__,
            lambda: list(OTHER), queue)[0])


CALLED = {"macos": "macos_integration.yaml", "ios": "ios_integration.yaml"}
# What the called job runs on. The ios27 shard's image is fixed in the workflow:
# no input or guard answer can move it to the Mac.
PICKED = "fromJSON(inputs.runs_on || needs.guard.outputs.runs_on)"
RUNS_ON = {"ios": "${{ inputs.shard == 'ios27' && 'xcode-27' || %s }}" % PICKED,
           "macos": "${{ %s }}" % PICKED}


class RefNameTest(unittest.TestCase):
    def test_workflows_name_remote_branches_in_full(self):
        # A tag named origin/<branch> wins over the short name.
        workflows = os.path.join(HERE, "..", "..", ".github", "workflows")
        for path in sorted(glob.glob(os.path.join(workflows, "*.y*ml"))):
            with self.subTest(workflow=os.path.basename(path)), \
                    open(path, encoding="utf-8") as f:
                self.assertEqual(re.findall(r"""(?m)^(?!\s*#).*[ "']origin/.*$""",
                                            f.read()), [])


class MacJobRecheckTest(unittest.TestCase):
    """The Mac job's own first step, for a runner a guard granted earlier."""

    name = "macos"

    def jobs(self):
        return DispatchedWorkflowTest.load(self, CALLED[self.name])["jobs"]

    def job(self):
        return self.jobs()[self.name]

    def test_it_is_first_and_only_for_a_granted_mac(self):
        step = self.job()["steps"][0]
        # A normal run passes runs_on, so today's routing does not get it.
        self.assertEqual(step["if"], "${{ inputs.runs_on == '' && "
                         "contains(needs.guard.outputs.runs_on, 'self-hosted') }}")
        self.assertEqual(step["working-directory"], "${{ github.workspace }}")
        self.assertEqual(step["env"], {
            "REPO": "${{ github.repository }}",
            "MG_HEAD": "${{ github.sha }}",
            "QUEUE_RUNNER": "${{ vars.OIDC_QUEUE_APPLE_RUNNER }}",
            "GH_TOKEN": "${{ github.token }}",
        })

    def test_its_job_may_read_what_the_guard_reads(self):
        jobs = self.jobs()
        self.assertEqual(jobs[self.name].get("permissions"),
                         jobs["guard"]["permissions"])

    def test_the_checkouts_take_the_runs_own_commit(self):
        jobs = self.jobs()
        checkouts = [s for job in ("guard", self.name) for s in jobs[job]["steps"]
                     if s.get("uses", "").startswith("actions/checkout@")
                     and "repository" not in s.get("with", {})]
        self.assertEqual([s.get("with") for s in checkouts],
                         [{"filter": "blob:none"}, None])

    @unittest.skipIf(os.name == "nt" or not shutil.which("jq"),
                     "runs the workflow's bash step; CI is Linux")
    def test_the_step_passes_only_a_live_head(self):
        step = self.job()["steps"][0]
        cases = [("live", queue_answer("x", "abc"), "", 0, True),
                 ("gone", queue_answer("abcdef"), "", 0, False),
                 ("variable set since", queue_answer("abc"), "hosted", 0, False),
                 ("curl failed", queue_answer("abc"), "", 22, False)]
        cases += [(n, a, "", 0, False) for n, a in NO_HEADS.items()]
        for name, answer, variable, code, passes in cases:
            with self.subTest(name=name), tempfile.TemporaryDirectory() as d:
                with open(os.path.join(d, "curl"), "w") as f:
                    f.write('#!/bin/sh\ncat > "$SENT"\nprintf %s "$ANSWER"\n'
                            f"exit {code}\n")
                os.chmod(os.path.join(d, "curl"), 0o755)
                sent = os.path.join(d, "sent")
                r = subprocess.run(
                    ["bash", "-eo", "pipefail", "-c", step["run"]], cwd=d,
                    capture_output=True, encoding="utf-8",
                    env={**os.environ, "PATH": d + os.pathsep + os.environ["PATH"],
                         "ANSWER": answer, "SENT": sent, "REPO": REPO,
                         "MG_HEAD": "abc", "QUEUE_RUNNER": variable,
                         "GH_TOKEN": "t",
                         "GITHUB_GRAPHQL_URL": "https://example.invalid/graphql"})
                self.assertEqual(r.returncode == 0, passes, r.stderr)
                if name == "live":
                    with open(sent) as f:
                        body = json.load(f)
                    self.assertEqual(body["query"].split(),
                                     apple_runner.QUEUE_QUERY.split())
                    self.assertEqual(body["variables"], dict(
                        zip(("owner", "name"), REPO.split("/"))))



class IosJobRecheckTest(MacJobRecheckTest):
    name = "ios"


@unittest.skipIf(os.name == "nt", "runs the workflow's bash step; CI is Linux")
class KeychainOfTheMacTest(unittest.TestCase):
    """A self-hosted Mac's login keychain belongs to the person who owns it."""

    def run_step(self, runner, browser):
        """The arguments of each test run, and the job summary."""
        steps = DispatchedWorkflowTest.load(self, "macos_integration.yaml")[
            "jobs"]["macos"]["steps"]
        step = next(s for s in steps if s.get("id") == "integration")
        with tempfile.TemporaryDirectory() as d:
            os.mkdir(os.path.join(d, "tool"))
            with open(os.path.join(d, "tool", "run_tallied.sh"), "w") as f:
                f.write('printf "%s\\n" "$*" >> "$RUNS"\n')
            runs, summary = (os.path.join(d, name) for name in ("runs", "summary"))
            open(summary, "w").close()
            subprocess.run(
                ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c",
                 step["run"]],
                cwd=d, check=True, capture_output=True,
                env={**os.environ, "RUNS": runs, "GITHUB_STEP_SUMMARY": summary,
                     "RUNNER_ENVIRONMENT": runner, "CONFORMANCE_BROWSER": browser,
                     "OIDC_CONFORMANCE_TOKEN": ""})
            with open(runs) as f, open(summary) as s:
                return f.read().splitlines(), s.read()

    def test_every_run_on_it_keeps_the_tokens_in_memory(self):
        runs, summary = self.run_step("self-hosted", "devtools:http://x")
        self.assertEqual(len(runs), 3)
        for run in runs:
            self.assertIn(" --dart-define=EXAMPLE_STORE=memory ", run)
        self.assertIn("did not test the keychain", summary)

    def test_a_hosted_run_uses_the_keychain(self):
        runs, summary = self.run_step("github-hosted", "native")
        self.assertEqual(len(runs), 3)
        for run in runs:
            self.assertNotIn("EXAMPLE_STORE", run)
        self.assertEqual(summary, "")


class DispatchedWorkflowTest(unittest.TestCase):
    """A dispatched run is a way onto the Mac: it decides for itself."""

    def load(self, name):
        yq = shutil.which("yq")
        if yq is None:
            self.skipTest("yq not on PATH; the ci-gate job runs this")
        r = subprocess.run([yq, "-o=json", ".", os.path.join(WORKFLOWS, name)],
                           capture_output=True, check=True)
        return json.loads(r.stdout)

    def test_dispatch_cannot_name_a_runner_label(self):
        for name in CALLED.values():
            with self.subTest(workflow=name):
                inputs = self.load(name)["on"]["workflow_dispatch"]["inputs"]
                self.assertNotIn("runs_on", inputs)
                self.assertEqual(inputs["runner"]["options"],
                                 ["hosted", "self-hosted"])

    def test_the_guard_runs_mains_copy_and_takes_nothing_from_the_ref(self):
        for job, name in CALLED.items():
            with self.subTest(workflow=name):
                guard = self.load(name)["jobs"]["guard"]
                self.assertEqual(guard["runs-on"], "ubuntu-latest")
                self.assertEqual(guard["steps"][-1]["env"]["JOB"], job)
                self.assertEqual(guard["if"], "${{ inputs.runs_on == '' }}")
                self.assertEqual(guard["steps"][-1]["env"], {
                    "EVENT_NAME": "${{ github.event_name }}",
                    "REPO": "${{ github.repository }}",
                    "REF": "${{ github.ref }}",
                    "MG_HEAD": "${{ github.sha }}",
                    "JOB": job,
                    "REQUESTED": "${{ inputs.runner }}",
                    "QUEUE_RUNNER": "${{ vars.OIDC_QUEUE_APPLE_RUNNER }}",
                    "GH_TOKEN": "${{ github.token }}",
                })
                # A full clone fetches every tag, and a tag shadows a branch's
                # short name.
                self.assertNotIn("fetch-depth", guard["steps"][0]["with"])
                run = guard["steps"][-1]["run"]
                self.assertIn("refs/guard/main:tool/ci/apple_runner.py", run)
                self.assertNotIn("python3 tool/ci/", run)
                self.assertNotIn("${{", run)

    def test_every_job_waits_for_the_guard(self):
        for name in CALLED.values():
            with self.subTest(workflow=name):
                for job_id, job in self.load(name)["jobs"].items():
                    if job_id == "guard":
                        continue
                    self.assertEqual(job["needs"], "guard")
                    self.assertEqual(
                        job["if"],
                        "${{ !cancelled() && (needs.guard.result == 'success' || "
                        "(needs.guard.result == 'skipped' && inputs.runs_on != '')) }}")
                    self.assertEqual(job["runs-on"], RUNS_ON[job_id])

    def test_the_caller_grants_what_the_guard_asks_for(self):
        caller = self.load("tests.yaml")["jobs"]["macos"]
        asked = self.load("macos_integration.yaml")["jobs"]["guard"]["permissions"]
        for scope, level in asked.items():
            self.assertEqual(caller.get("permissions", {}).get(scope), level,
                             scope)


def git(cwd, *args):
    return subprocess.run(
        ["git", "-c", "user.name=t", "-c", "user.email=t@t",
         "-c", "protocol.file.allow=always", *args],
        cwd=cwd, check=True, capture_output=True, encoding="utf-8").stdout.strip()


def commit(repo, subject, files):
    for path, text in files.items():
        full = os.path.join(repo, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
    git(repo, "add", "-A")
    git(repo, "commit", "-qm", subject)
    return git(repo, "rev-parse", "HEAD")


class QueueRepo:
    """main, then a fork's PR (#1), then this repo's PR (#2), with a tag named
    like main's short name on the fork's commit: it would hide that commit."""

    def __init__(self, directory, script="print('main copy')\n"):
        self.origin = os.path.join(directory, "origin")
        os.makedirs(self.origin)
        git(self.origin, "init", "-q", "-b", "main")
        git(self.origin, "config", "uploadpack.allowFilter", "true")
        git(self.origin, "config", "uploadpack.allowAnySHA1InWant", "true")
        commit(self.origin, "base", {"tool/ci/apple_runner.py": script})
        git(self.origin, "checkout", "-qb", "queue")
        fork = commit(self.origin, "evil (#1)",
                      {"tool/ci/apple_runner.py": "print('TAG COPY')\n"})
        self.head = commit(self.origin, "fine (#2)", {"a.txt": "a"})
        for tag in ("origin/main", "guard/main"):
            git(self.origin, "tag", tag, fork)


class GuardGrantTest(unittest.TestCase):
    """main() in guard mode, against a real repository."""

    def guard(self, fork_head, queued=None, job_env=None, answer=None):
        with tempfile.TemporaryDirectory() as d:
            repo = QueueRepo(d)
            work = os.path.join(d, "work")
            git(d, "clone", "-q", repo.origin, work)
            git(work, "fetch", "-q", "origin", "+refs/heads/main:refs/guard/main")
            git(work, "fetch", "-q", "--tags", "origin")
            real = apple_runner.output

            def output(*args):
                if args[0] == "git":
                    return real("git", "-C", work, *args[1:])
                if args[1:3] == ("api", "graphql"):
                    entries = [{"headCommit": {"oid": queued or repo.head}}]
                    if answer is not None:
                        return answer
                    return json.dumps({"data": {"repository": {"mergeQueue": {
                        "entries": {"nodes": entries}}}}})
                number = int(args[-1].rsplit("/", 1)[1])
                return json.dumps(pull(head=fork_head if number == 1 else REPO))

            out = os.path.join(d, "out")
            env = {"EVENT_NAME": "workflow_dispatch", "REPO": REPO,
                   "REF": "refs/heads/gh-readonly-queue/main/pr-2-abc",
                   "MG_HEAD": repo.head, "JOB": "ios", "QUEUE_RUNNER": "",
                   "REQUESTED": "self-hosted", "GITHUB_OUTPUT": out}
            if job_env is not None:
                # apple-runner's own mode: a merge_group run of tests.yaml.
                env = {**job_env, "REPO": REPO, "MG_HEAD": repo.head,
                       "JOB": "", "GITHUB_OUTPUT": out}
                git(work, "fetch", "-q", "origin",
                    "+refs/heads/main:refs/remotes/origin/main")
            with mock.patch.dict(os.environ, env), \
                    mock.patch.object(apple_runner, "output", output), \
                    mock.patch("builtins.print"):
                apple_runner.main()
            with open(out) as f:
                return f.read()

    def test_an_eligible_group_gets_the_mac_labels(self):
        self.assertEqual(
            self.guard(REPO),
            f"runs_on={json.dumps(apple_runner.MAC_LABELS)}\n")

    def test_no_answer_without_a_head_gets_the_mac(self):
        for name, answer in NO_HEADS.items():
            with self.subTest(name=name), self.assertRaises(SystemExit):
                self.guard(REPO, answer=answer)

    def test_a_queue_listing_another_head_is_refused(self):
        with self.assertRaises(SystemExit):
            self.guard(REPO, queued="0" * 40)

    def test_a_tag_cannot_hide_a_forks_commit_from_a_merge_group_run(self):
        env = {"EVENT_NAME": "merge_group", "MG_BASE_REF": "refs/heads/main",
               "QUEUE_RUNNER": ""}
        self.assertIn("self_hosted=true", self.guard(REPO, job_env=env))
        self.assertIn("self_hosted=false",
                      self.guard("someone/oidc", job_env=env))

    def test_a_tag_cannot_hide_a_forks_commit(self):
        with self.assertRaises(SystemExit):
            self.guard("someone/oidc")


@unittest.skipIf(os.name == "nt", "runs the workflow's bash step; CI is Linux")
class GuardStepTest(unittest.TestCase):
    def test_the_step_runs_mains_copy_whatever_the_tags_say(self):
        for name in CALLED.values():
            with self.subTest(workflow=name):
                step = DispatchedWorkflowTest.load(self, name)[
                    "jobs"]["guard"]["steps"][-1]
                with tempfile.TemporaryDirectory() as d:
                    repo = QueueRepo(d)
                    work = os.path.join(d, "work")
                    # As actions/checkout leaves it: one commit, no other refs.
                    git(d, "init", "-q", work)
                    git(work, "remote", "add", "origin",
                        "file://" + repo.origin)
                    git(work, "fetch", "-q", "--no-tags", "--depth=1",
                        "origin", repo.head)
                    git(work, "checkout", "-q", "FETCH_HEAD")
                    git(work, "fetch", "-q", "origin",
                        "+refs/tags/*:refs/tags/*")
                    r = subprocess.run(
                        ["bash", "-e", "-c", step["run"]], cwd=work,
                        env={**os.environ, "RUNNER_TEMP": d}, check=True,
                        capture_output=True, encoding="utf-8")
                    self.assertEqual(r.stdout, "main copy\n")
                    self.assertEqual(
                        git(work, "log", "--format=%s",
                            f"refs/guard/main..{repo.head}").splitlines(),
                        ["fine (#2)", "evil (#1)"])


class OtherEventTest(unittest.TestCase):
    def test_push_and_dispatch_are_hosted(self):
        for event in ["push", "workflow_dispatch", "pull_request_target"]:
            with self.subTest(event=event):
                self.assertFalse(decide(pr(EVENT_NAME=event)))


class MainTest(unittest.TestCase):
    def test_writes_the_output(self):
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "out")
            env = {**os.environ, **pr(), "GITHUB_OUTPUT": out}
            subprocess.run([sys.executable, os.path.join(HERE, "apple_runner.py")],
                           env=env, check=True, capture_output=True)
            with open(out) as f:
                self.assertEqual(f.read(),
                                 "self_hosted=true\nmacos_self_hosted=true\n")


class WorkflowTest(unittest.TestCase):
    def jobs(self, name):
        yq = shutil.which("yq")
        if yq is None:
            self.skipTest("yq not on PATH; the ci-gate job runs this")
        r = subprocess.run([yq, "-o=json", ".jobs", os.path.join(WORKFLOWS, name)],
                           capture_output=True, check=True)
        return json.loads(r.stdout)

    def test_apple_jobs_use_the_picked_runner(self):
        jobs = self.jobs("tests.yaml")
        for name, output in [("ios", "self_hosted"),
                             ("macos", "macos_self_hosted")]:
            with self.subTest(job=name):
                job = jobs[name]
                self.assertIn("apple-runner", needs_of(job))
                value = job["with"]["runs_on"]
                self.assertIn(
                    f"needs.apple-runner.outputs.{output} == 'true'", value)
                self.assertNotIn("github.event", value)
                self.assertEqual(
                    jobs["apple-runner"]["outputs"][output],
                    "${{ steps.pick.outputs.%s }}" % output)

    def test_self_hosted_timeouts_cover_the_lock_wait_and_the_run(self):
        for name, workflow in [("ios", "ios_integration.yaml"),
                               ("macos", "macos_integration.yaml")]:
            with self.subTest(job=name):
                job = self.jobs(workflow)[name]
                self.assertIn(
                    "contains(inputs.runs_on || needs.guard.outputs.runs_on, "
                    "'self-hosted') &&", job["timeout-minutes"])
                self.assertGreaterEqual(
                    self_hosted_minutes(job),
                    LOCK_MAX_WAIT_S // 60 + RUN_BUDGET_MIN[name])

    def test_lock_wait_matches_the_hook(self):
        with open(HOOKS, encoding="utf-8") as f:
            found = re.search(r"CI_LOCK_MAX_WAIT_S:-(\d+)", f.read())
        if found is None:
            self.skipTest("the hooks here have no job lock")
        self.assertEqual(int(found.group(1)), LOCK_MAX_WAIT_S)

    def test_full_history_only_for_a_merge_group(self):
        checkout = self.jobs("tests.yaml")["apple-runner"]["steps"][0]
        self.assertEqual(checkout["with"]["fetch-depth"],
                         "${{ github.event_name == 'merge_group' && '0' || '1' }}")


if __name__ == "__main__":
    unittest.main()
