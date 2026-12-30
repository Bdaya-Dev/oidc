"""Self-test for check_changelog_commits.py.

Run: python3 -m unittest tool/ci/test_check_changelog_commits.py
"""

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

import yaml

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import check_changelog_commits as ccc  # noqa: E402

PACKAGES = ["packages/oidc", "packages/oidc_core"]
CI_YAML = os.path.join(HERE, "..", "..", ".github", "workflows", "ci.yaml")


def check(message, *files):
    return ccc.check_commit(ccc.Commit("0" * 40, message, list(files)), PACKAGES)


class CheckCommitTest(unittest.TestCase):
    def test_fix_in_lib_is_fine(self):
        self.assertIsNone(check("fix(oidc_core): reject a bad issuer", "packages/oidc_core/lib/src/a.dart"))

    def test_fix_with_ci_scope_touching_a_package_is_flagged(self):
        p = check("fix(ci): respect the macOS cap", ".github/workflows/tests.yaml", "packages/oidc/example/patrol_test/app_test.dart")
        self.assertIsNotNone(p)
        self.assertEqual(p.packages, ["oidc"])
        self.assertIn("scope", p.reason)

    def test_ci_scope_outside_packages_is_fine(self):
        # melos never sees it: no package folder is touched.
        self.assertIsNone(check("fix(ci): pin an action", ".github/workflows/tests.yaml"))

    def test_test_only_fix_is_flagged(self):
        p = check("fix(oidc_core): make a test less flaky", "packages/oidc_core/test/a_test.dart")
        self.assertIsNotNone(p)
        self.assertIn("don't ship", p.reason)

    def test_example_only_feat_is_flagged(self):
        self.assertIsNotNone(check("feat(oidc_example): a new page", "packages/oidc/example/lib/page.dart"))

    def test_mixed_shipping_and_test_files_is_fine(self):
        self.assertIsNone(
            check(
                "fix(oidc_core): handle an empty response",
                "packages/oidc_core/lib/src/a.dart",
                "packages/oidc_core/test/a_test.dart",
            )
        )

    def test_unlisted_types_are_fine(self):
        for header in ("ci(oidc): x", "test(oidc_core): x", "chore(oidc): x", "build(deps): x", "style: x"):
            self.assertIsNone(check(header, "packages/oidc/test/a_test.dart"), header)

    def test_docs_touching_example_is_fine(self):
        self.assertIsNone(check("docs(oidc): explain the example", "packages/oidc/example/README.md"))

    def test_docs_with_test_scope_is_flagged(self):
        self.assertIsNotNone(check("docs(test): describe the harness", "packages/oidc/example/README.md"))

    def test_breaking_footer_makes_any_type_listed(self):
        message = "chore(oidc): drop a test helper\n\nBREAKING CHANGE: something"
        self.assertIsNotNone(check(message, "packages/oidc/test/helper.dart"))

    def test_type_is_case_insensitive(self):
        self.assertIsNotNone(check("Fix(oidc_core): flaky test", "packages/oidc_core/test/a_test.dart"))

    def test_non_conventional_header_is_ignored(self):
        self.assertIsNone(check("Update a test", "packages/oidc_core/test/a_test.dart"))

    def test_package_config_files_do_not_ship(self):
        self.assertIsNotNone(check("fix(oidc_core): lint", "packages/oidc_core/analysis_options.yaml"))

    def test_pubspec_and_readme_ship(self):
        self.assertIsNone(check("fix(oidc_core): bump a dependency", "packages/oidc_core/pubspec.yaml"))
        self.assertIsNone(check("fix(oidc_core): broken link", "packages/oidc_core/README.md"))

    def test_web_redirect_page_ships(self):
        # Apps copy example/web/redirect.html; a fix there is user-facing.
        self.assertIsNone(
            check(
                "fix(oidc_web_core,oidc): redirect.html prefers a JARM JWT's state",
                "packages/oidc/example/web/redirect.html",
                "packages/oidc_core/test/jarm_redirect_html_test.dart",
            )
        )
        # The one for oidc 5.x is copied too.
        self.assertIsNone(
            check(
                "fix(oidc_web_core): the page for 5.x closes itself",
                "packages/oidc_web_core/example/web/redirect_5x.html",
            )
        )

    def test_pub_dev_example_file_ships(self):
        self.assertIsNone(check("fix(oidc_core): correct the example", "packages/oidc_core/example/main.dart"))
        self.assertIsNone(check("fix(oidc_core): correct the example", "packages/oidc_core/example/oidc_core_example.dart"))

    def test_other_example_files_do_not_ship(self):
        self.assertIsNotNone(check("fix(oidc): conformance page", "packages/oidc/example/lib/pages/conformance.dart"))
        self.assertIsNotNone(check("fix(oidc): web shell", "packages/oidc/example/web/index.html"))

    def test_nested_package_counts_for_its_parent(self):
        p = check("fix(ci): example only", "packages/oidc/example/lib/main.dart")
        self.assertEqual(p.packages, ["oidc"])


class BreakingCommitTest(unittest.TestCase):
    def test_bang_before_the_colon(self):
        for message in ("feat!: x", "fix(oidc_core)!: x", "refactor(a/b.c)!: x"):
            self.assertTrue(ccc.is_breaking(message), message)

    def test_footers(self):
        for message in (
            "feat: x\n\nBREAKING CHANGE: the api is gone",
            "feat: x\n\nBREAKING-CHANGE: the api is gone",
            "feat: x\n\nSome body.\n\nRefs: #1\nBREAKING CHANGE: the api is gone",
            "feat: x\n\nReviewed-by: a\n\nBREAKING CHANGE: the api is gone",
            "feat: x\r\n\r\nBREAKING CHANGE: the api is gone",
        ):
            self.assertTrue(ccc.is_breaking(message), message)

    def test_not_a_footer(self):
        for message in (
            "feat: x",
            "feat: say breaking change: in the subject",
            "feat: x\n\nThis is not a breaking change.",
            "feat: x\n\nThe old note read\nBREAKING CHANGE: nothing, it is quoted prose.",
            "feat: x\nBREAKING CHANGE: no blank line before it",
            "feat: x\n\nbreaking change: the token is case sensitive",
            "feat: x\n\n  BREAKING CHANGE: indented, so a quote",
        ):
            self.assertFalse(ccc.is_breaking(message), message)


class SharedShippingRuleTest(unittest.TestCase):
    """Both blocking rules ask touches_shipping() what reaches users."""

    def rules(self):
        title_rule = ccc.check_commit(
            ccc.Commit("0" * 40, "fix(oidc_core): x", ["packages/oidc_core/lib/a.dart"]), PACKAGES
        )
        bang_rule = ccc.hidden_breaking_commits(
            "fix(oidc_core): x",
            [ccc.Commit("0" * 40, "ci!: x", ["packages/oidc_core/lib/a.dart"])],
            ["packages/oidc_core/lib/a.dart"],
            PACKAGES,
        )
        return title_rule is not None, bool(bang_rule)

    def test_commit_own_files_are_classified_by_the_same_function(self):
        files = ["packages/oidc_core/test/a_test.dart"]
        commits = [ccc.Commit("0" * 40, "ci!: x", files)]
        lib = ["packages/oidc_core/lib/a.dart"]

        def ships_the_pr_only(touched):
            return touched == {"packages/oidc_core": ["lib/a.dart"]}

        with mock.patch.object(ccc, "touches_shipping", side_effect=ships_the_pr_only):
            self.assertEqual(ccc.hidden_breaking_commits("fix: x", commits, lib, PACKAGES), [])
        with mock.patch.object(ccc, "touches_shipping", return_value=True):
            self.assertEqual(ccc.hidden_breaking_commits("fix: x", commits, lib, PACKAGES), commits)

    def test_changing_the_one_function_changes_both_rules(self):
        with mock.patch.object(ccc, "touches_shipping", return_value=True):
            self.assertEqual(self.rules(), (False, True))
        with mock.patch.object(ccc, "touches_shipping", return_value=False):
            self.assertEqual(self.rules(), (True, False))


class DiscoverPackagesTest(unittest.TestCase):
    def test_skips_unpublished_and_non_packages(self):
        with tempfile.TemporaryDirectory() as root:
            def pubspec(name, body):
                os.makedirs(os.path.join(root, "packages", name))
                with open(os.path.join(root, "packages", name, "pubspec.yaml"), "w") as f:
                    f.write(body)

            pubspec("published", "name: published\n")
            pubspec("private", "name: private\npublish_to: none\n")
            pubspec("quoted", "name: quoted\npublish_to: 'none'\n")
            os.makedirs(os.path.join(root, "packages", "not_a_package"))
            self.assertEqual(ccc.discover_package_dirs(root), ["packages/published"])


class RepoTestCase(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.root = self.dir.name
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.email", "t@example.com")
        self.git("config", "user.name", "t")
        self.git("config", "commit.gpgsign", "false")
        self.write("packages/oidc_core/pubspec.yaml", "name: oidc_core\n")
        self.commit("chore: init")

    def git(self, *args):
        return subprocess.run(["git", *args], cwd=self.root, check=True, capture_output=True, text=True).stdout

    def write(self, path, text):
        full = os.path.join(self.root, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w") as f:
            f.write(text)

    def commit(self, message):
        self.git("add", "-A")
        self.git("commit", "-q", "-m", message)

class EndToEndTest(RepoTestCase):
    def run_script(self, *extra):
        return subprocess.run(
            [sys.executable, os.path.join(HERE, "check_changelog_commits.py"), "main", "HEAD", *extra],
            cwd=self.root,
            capture_output=True,
            text=True,
        )

    def breaking_branch(self, message):
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/lib/a.dart", "void a() {}\n")
        self.commit(message)
        self.write("packages/oidc_core/lib/b.dart", "void b() {}\n")
        self.commit("test(oidc_core): a later commit")

    def test_breaking_subject_needs_a_bang_title(self):
        self.breaking_branch("feat(oidc_core)!: drop an api")
        result = self.run_script("--title", "feat(oidc_core): drop an api")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error title=PR title hides a breaking change", result.stdout)

    def squash_on_main(self, subject):
        self.git("checkout", "-q", "main")
        self.write("packages/oidc_core/lib/a.dart", "void a() {}\n")
        self.commit(subject)
        self.git("checkout", "-q", "topic")

    def test_breaking_commit_already_squashed_on_main_is_skipped(self):
        self.breaking_branch("feat(oidc_core)!: drop an api")
        self.squash_on_main("feat(oidc_core)!: drop an api (#732)")
        result = self.run_script("--title", "feat(oidc_core): use the new api")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_breaking_commit_not_yet_on_main_is_still_reported(self):
        self.breaking_branch("feat(oidc_core)!: drop an api")
        self.squash_on_main("feat(oidc_core)!: drop another api (#732)")
        result = self.run_script("--title", "feat(oidc_core): use the new api")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)

    def test_breaking_footer_needs_a_bang_title(self):
        self.breaking_branch("feat(oidc_core): drop an api\n\nBREAKING CHANGE: it is gone")
        result = self.run_script("--title", "feat(oidc_core): drop an api")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error title=PR title hides a breaking change", result.stdout)

    def test_breaking_commit_with_a_bang_title_passes(self):
        self.breaking_branch("feat(oidc_core): drop an api\n\nBREAKING CHANGE: it is gone")
        result = self.run_script("--title", "feat(oidc_core)!: drop an api")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_non_breaking_commits_pass_with_any_valid_title(self):
        self.breaking_branch("feat(oidc_core): add an api\n\nNot a breaking change.")
        for title in ("feat(oidc_core): add an api", "fix: a fix", "chore(oidc_core)!: stricter"):
            result = self.run_script("--title", title)
            self.assertEqual(result.returncode, 0, title + result.stdout + result.stderr)

    def test_breaking_commit_already_on_main_is_ignored(self):
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/lib/a.dart", "void a() {}\n")
        self.commit("fix(oidc_core): a real fix")
        self.git("checkout", "-q", "main")
        self.write("packages/oidc_core/lib/m.dart", "void m() {}\n")
        self.commit("feat(oidc_core)!: on main")
        self.git("checkout", "-q", "topic")
        self.git("merge", "-q", "--no-edit", "main")
        result = self.run_script("--title", "fix(oidc_core): a real fix")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_breaking_commit_with_nothing_shipping_needs_no_bang(self):
        # A `!` title would fail here too, as non-shipping work in a CHANGELOG.
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/test/helper.dart", "void a() {}\n")
        self.commit("chore(oidc_core)!: drop a test helper")
        result = self.run_script("--title", "test(oidc_core): drop a helper")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_non_shipping_breaking_commit_needs_no_bang(self):
        # Without the squash, melos would give this commit's `!` to no package.
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/test/helper.dart", "void a() {}\n")
        self.commit("test(oidc_core)!: drop a test helper")
        self.write("packages/oidc_core/lib/a.dart", "void a() {}\n")
        self.commit("fix(oidc_core): a real fix")
        result = self.run_script("--title", "fix(oidc_core): a real fix")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_breaking_workflow_commit_needs_no_bang(self):
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/lib/a.dart", "void a() {}\n")
        self.commit("fix(oidc_core): a real fix")
        self.write(".github/workflows/a.yaml", "on: push\n")
        self.commit("ci!: rename a required check")
        result = self.run_script("--title", "fix(oidc_core): a real fix")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def two_commits(self, first, first_paths, second, second_path):
        self.git("checkout", "-q", "-b", "topic")
        for path in first_paths:
            self.write(path, "a\n")
        self.commit(first)
        self.write(second_path, "b\n")
        self.commit(second)

    def assert_needs_bang(self, title):
        result = self.run_script("--title", title)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error title=PR title hides a breaking change", result.stdout)

    def test_listed_type_bang_counts_wherever_its_files_are(self):
        # The `!` sits on the announcement and the break is in an unmarked commit.
        self.two_commits(
            "feat(oidc_core)!: announce",
            ["docs/migration/v2.md", "packages/oidc_core/test/a_test.dart"],
            "refactor(oidc_core): remove an api",
            "packages/oidc_core/lib/a.dart",
        )
        self.assert_needs_bang("refactor(oidc_core): remove an api")

    def test_unlisted_type_bang_on_shipping_files_counts(self):
        self.two_commits(
            "ci!: drop an api",
            ["packages/oidc_core/lib/a.dart"],
            "test(oidc_core): cover it",
            "packages/oidc_core/test/a_test.dart",
        )
        self.assert_needs_bang("fix(oidc_core): drop an api")

    def test_listed_type_bang_on_a_workflow_is_taken_as_a_user_facing_break(self):
        self.two_commits(
            "feat(ci)!: rename a required check",
            [".github/workflows/a.yaml"],
            "fix(oidc_core): a real fix",
            "packages/oidc_core/lib/a.dart",
        )
        self.assert_needs_bang("fix(oidc_core): a real fix")

    def test_unlisted_type_bang_on_non_shipping_files_is_ignored(self):
        # A deliberate trade-off: a break hidden under an unlisted type is missed.
        self.two_commits(
            "chore(oidc)!: rework the tests",
            ["packages/oidc_core/test/a_test.dart"],
            "refactor(oidc_core): change something",
            "packages/oidc_core/lib/a.dart",
        )
        result = self.run_script("--title", "refactor(oidc_core): change something")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_shipping_file_with_a_non_ascii_name_counts(self):
        # An unlisted type, so only the commit's own file list can make it count.
        # Without -z, git would print this name quoted and escaped.
        self.git("config", "core.quotepath", "true")
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/lib/\u00fcn\u00efcode.dart", "void a() {}\n")
        self.commit("chore!: drop an api")
        self.assert_needs_bang("fix(oidc_core): drop an api")

    def test_upper_case_listed_type_counts(self):
        # The files don't ship, so only the listed type can make it count.
        self.two_commits(
            "FEAT(oidc_core)!: announce",
            ["packages/oidc_core/test/a_test.dart"],
            "refactor(oidc_core): remove an api",
            "packages/oidc_core/lib/a.dart",
        )
        self.assert_needs_bang("refactor(oidc_core): remove an api")

    def test_reverted_breaking_change_needs_no_bang(self):
        # The PR ships nothing in the end, so a `!` title would fail too.
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/lib/a.dart", "void a() {}\n")
        self.commit("feat(oidc_core)!: add an api")
        self.git("rm", "-q", "packages/oidc_core/lib/a.dart")
        self.write("packages/oidc_core/test/a_test.dart", "void main() {}\n")
        self.commit("test(oidc_core): keep only the test")
        result = self.run_script("--title", "test(oidc_core): cover a case")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_title_ignores_files_added_to_main_since_the_branch_started(self):
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/test/a_test.dart", "void main() {}\n")
        self.commit("test(oidc_core): cover a case")
        self.git("checkout", "-q", "main")
        self.write("packages/oidc_core/lib/m.dart", "void m() {}\n")
        self.commit("fix(oidc_core): on main")
        self.git("checkout", "-q", "topic")
        result = self.run_script("--title", "fix(oidc_core): cover a case")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error title=PR title would reach a CHANGELOG", result.stdout)

    def test_commit_subjects_are_not_checked(self):
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/test/a_test.dart", "void main() {}\n")
        self.commit("fix(oidc_core): flaky test")
        result = self.run_script("--title", "test(oidc_core): deflake a test")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("::warning", result.stdout)

    def test_missing_title_exits_2(self):
        self.assertEqual(self.run_script().returncode, 2)

    def test_title_mode_fails_a_bad_title(self):
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/test/a_test.dart", "void main() {}\n")
        self.commit("test(oidc_core): cover a case")
        result = self.run_script("--title", "fix(oidc_core): deflake a test")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error title=PR title", result.stdout)

    def test_title_is_checked_against_the_whole_diff(self):
        # One commit touches lib/, so a fix title is right for the PR as a whole.
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/test/a_test.dart", "void main() {}\n")
        self.commit("test(oidc_core): cover a case")
        self.write("packages/oidc_core/lib/a.dart", "void a() {}\n")
        self.commit("fix(oidc_core): a real fix")
        result = self.run_script("--title", "fix(oidc_core): a real fix")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_title_mode_writes_a_step_summary(self):
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/lib/a.dart", "void a() {}\n")
        self.commit("fix(oidc_core): a real fix")
        summary = os.path.join(self.root, "summary.md")
        result = subprocess.run(
            [sys.executable, os.path.join(HERE, "check_changelog_commits.py"), "main", "HEAD",
             "--title", "fix(oidc_core): a real fix"],
            cwd=self.root,
            capture_output=True,
            text=True,
            env={**os.environ, "GITHUB_STEP_SUMMARY": summary},
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        with open(summary) as f:
            self.assertIn("PR title passes", f.read())

    def test_title_ignores_files_merged_in_from_main(self):
        # The PR only adds a test, so a fix title fails even though main's merged
        # commit changed lib/.
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/test/a_test.dart", "void main() {}\n")
        self.commit("test(oidc_core): cover a case")
        self.git("checkout", "-q", "main")
        self.write("packages/oidc_core/lib/m.dart", "void m() {}\n")
        self.commit("fix(oidc_core): on main")
        self.git("checkout", "-q", "topic")
        self.git("merge", "-q", "--no-edit", "main")
        result = self.run_script("--title", "fix(oidc_core): cover a case")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)

    def test_non_ascii_path_is_matched(self):
        # Without -z, git prints this path quoted and octal-escaped, and it would
        # never match the package folder.
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/test/café_test.dart", "void main() {}\n")
        self.commit("fix(oidc_core): flaky test")
        result = self.run_script("--title", "fix(oidc_core): flaky test")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("touches oidc_core", result.stdout)

    def test_missing_title_value_exits_2(self):
        self.assertEqual(self.run_script("--title").returncode, 2)

    def test_bad_ref_exits_2(self):
        result = subprocess.run(
            [sys.executable, os.path.join(HERE, "check_changelog_commits.py"), "nope", "HEAD", "--title", "fix: x"],
            cwd=self.root,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 2)

class WorkflowStepTest(RepoTestCase):
    """Runs the check step of ci.yaml as the runner would, against a temp repo."""

    def run_step(self, title, event_base):
        with open(CI_YAML, encoding="utf-8") as f:
            steps = yaml.safe_load(f)["jobs"]["changelog-commits"]["steps"]
        (step,) = [s for s in steps if "--title" in s.get("run", "")]
        os.makedirs(os.path.join(self.root, "tool", "ci"), exist_ok=True)
        shutil.copy(os.path.join(HERE, "check_changelog_commits.py"), os.path.join(self.root, "tool", "ci"))
        # The values the step's `env:` expressions take for this event.
        values = {
            "${{ github.base_ref }}": "main",
            "${{ github.event.pull_request.base.sha }}": event_base,
            "${{ github.event.pull_request.head.sha }}": self.git("rev-parse", "HEAD").strip(),
            "${{ github.event.pull_request.title }}": title,
        }
        env = {k: v for k, v in os.environ.items() if k != "GITHUB_STEP_SUMMARY"}
        env.update({name: values[value] for name, value in step["env"].items()})
        return subprocess.run(
            [shutil.which("bash"), "-e", "-c", step["run"]],
            cwd=self.root,
            capture_output=True,
            text=True,
            env=env,
        )

    def merge_newer_main(self, path, message="test(oidc_core): the branch's own commit"):
        """A topic branch changing `path` that has merged a squashed `feat!:` from main.

        Returns the base the event still reports: main before it moved on.
        """
        old_base = self.git("rev-parse", "main").strip()
        self.git("checkout", "-q", "-b", "topic")
        self.write(path, "void a() {}\n")
        self.commit(message)
        self.git("checkout", "-q", "main")
        self.write("packages/oidc_core/lib/m.dart", "void m() {}\n")
        self.commit("feat(oidc_core)!: on main")
        self.git("checkout", "-q", "topic")
        self.git("merge", "-q", "--no-edit", "main")
        self.git("remote", "add", "origin", self.root)
        return old_base

    def test_breaking_commit_from_main_does_not_count(self):
        old_base = self.merge_newer_main("packages/oidc_core/lib/a.dart")
        result = self.run_step("fix(oidc_core): a fix", old_base)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Checked 1 commit(s)", result.stdout)

    def test_files_from_main_do_not_count(self):
        old_base = self.merge_newer_main("packages/oidc_core/test/a_test.dart")
        result = self.run_step("fix(oidc_core): a fix", old_base)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error title=PR title would reach a CHANGELOG", result.stdout)

    def test_breaking_commit_of_the_branch_still_counts(self):
        old_base = self.merge_newer_main("packages/oidc_core/lib/a.dart", "feat(oidc_core)!: drop an api")
        result = self.run_step("feat(oidc_core): drop an api", old_base)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error title=PR title hides a breaking change", result.stdout)

    def test_failed_fetch_fails_the_step(self):
        self.git("remote", "add", "origin", os.path.join(self.root, "nowhere"))
        result = self.run_step("fix: x", self.git("rev-parse", "main").strip())
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("Checked", result.stdout)


class WorkflowTest(unittest.TestCase):
    def test_job_runs_only_on_pull_requests(self):
        # The job reads github.event.pull_request.*, which other events such as
        # merge_group don't have; the script then exits 2.
        with open(CI_YAML, encoding="utf-8") as f:
            job = yaml.safe_load(f)["jobs"]["changelog-commits"]
        self.assertEqual(job.get("if"), "github.event_name == 'pull_request'")


if __name__ == "__main__":
    unittest.main()
