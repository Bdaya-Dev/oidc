"""Self-test for check_changelog_commits.py.

Run: python3 -m unittest tool/ci/test_check_changelog_commits.py
"""

import os
import subprocess
import sys
import tempfile
import unittest

import yaml

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import check_changelog_commits as ccc  # noqa: E402

PACKAGES = ["packages/oidc", "packages/oidc_core"]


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

    def test_pub_dev_example_file_ships(self):
        self.assertIsNone(check("fix(oidc_core): correct the example", "packages/oidc_core/example/main.dart"))
        self.assertIsNone(check("fix(oidc_core): correct the example", "packages/oidc_core/example/oidc_core_example.dart"))

    def test_other_example_files_do_not_ship(self):
        self.assertIsNotNone(check("fix(oidc): conformance page", "packages/oidc/example/lib/pages/conformance.dart"))
        self.assertIsNotNone(check("fix(oidc): web shell", "packages/oidc/example/web/index.html"))

    def test_nested_package_counts_for_its_parent(self):
        p = check("fix(ci): example only", "packages/oidc/example/lib/main.dart")
        self.assertEqual(p.packages, ["oidc"])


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


class EndToEndTest(unittest.TestCase):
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

    def run_script(self, *extra):
        return subprocess.run(
            [sys.executable, os.path.join(HERE, "check_changelog_commits.py"), "main", "HEAD", *extra],
            cwd=self.root,
            capture_output=True,
            text=True,
        )

    def test_title_mode_only_warns_about_commits(self):
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/test/a_test.dart", "void main() {}\n")
        self.commit("fix(oidc_core): flaky test")
        result = self.run_script("--title", "test(oidc_core): deflake a test")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("::warning", result.stdout)
        self.assertNotIn("::error", result.stdout)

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
            self.assertIn("PR title: passes", f.read())

    def test_single_commit_warning_points_at_squash_merge(self):
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/test/a_test.dart", "void main() {}\n")
        self.commit("fix(oidc_core): flaky test")
        result = self.run_script("--title", "test(oidc_core): deflake a test")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("A squash merge uses the PR title instead", result.stdout)

    def test_multi_commit_warning_points_at_squash_merge(self):
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/test/a_test.dart", "void main() {}\n")
        self.commit("fix(oidc_core): flaky test")
        self.write("packages/oidc_core/test/b_test.dart", "void main() {}\n")
        self.commit("test(oidc_core): another case")
        result = self.run_script("--title", "test(oidc_core): deflake tests")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("A squash merge uses the PR title instead", result.stdout)
        self.assertNotIn("rebase", result.stdout)
        self.assertNotIn("force", result.stdout)

    def test_merge_from_main_is_not_checked(self):
        # main gains a bad commit after the branch starts; the branch merges main.
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/lib/a.dart", "void a() {}\n")
        self.commit("fix(oidc_core): a real fix")
        self.git("checkout", "-q", "main")
        self.write("packages/oidc_core/test/m_test.dart", "void main() {}\n")
        self.commit("fix(oidc_core): flaky test on main")
        self.git("checkout", "-q", "topic")
        self.git("merge", "-q", "--no-edit", "main")
        result = self.run_script("--title", "fix(oidc_core): a real fix")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("flaky test on main", result.stdout)
        self.assertIn("Checked 1 commit(s)", result.stdout)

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
        result = self.run_script()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("touches oidc_core", result.stdout)

    def test_title_only_skips_commits(self):
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/test/a_test.dart", "void main() {}\n")
        self.commit("fix(oidc_core): flaky test")
        result = self.run_script("--title", "test(oidc_core): deflake a test", "--title-only")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("::warning", result.stdout)
        self.assertIn("Checked the PR title", result.stdout)

    def test_title_only_still_fails_a_bad_title(self):
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/test/a_test.dart", "void main() {}\n")
        self.commit("test(oidc_core): cover a case")
        result = self.run_script("--title", "fix(ci): deflake", "--title-only")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)

    def test_title_only_without_title_exits_2(self):
        self.assertEqual(self.run_script("--title-only").returncode, 2)

    def test_missing_title_value_exits_2(self):
        self.assertEqual(self.run_script("--title").returncode, 2)

    def test_flags_a_test_only_fix_on_a_branch(self):
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/test/a_test.dart", "void main() {}\n")
        self.commit("fix(oidc_core): flaky test")
        result = self.run_script()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error", result.stdout)

    def test_passes_a_clean_branch(self):
        self.git("checkout", "-q", "-b", "topic")
        self.write("packages/oidc_core/test/a_test.dart", "void main() {}\n")
        self.commit("test(oidc_core): cover a case")
        self.write("packages/oidc_core/lib/a.dart", "void a() {}\n")
        self.commit("fix(oidc_core): a real fix")
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_bad_ref_exits_2(self):
        result = subprocess.run(
            [sys.executable, os.path.join(HERE, "check_changelog_commits.py"), "nope", "HEAD"],
            cwd=self.root,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 2)

class WorkflowTest(unittest.TestCase):
    def test_job_runs_only_on_pull_requests(self):
        # The job reads github.event.pull_request.*, which other events such as
        # merge_group don't have; the script then exits 2.
        path = os.path.join(HERE, "..", "..", ".github", "workflows", "ci.yaml")
        with open(path, encoding="utf-8") as f:
            job = yaml.safe_load(f)["jobs"]["changelog-commits"]
        self.assertEqual(job.get("if"), "github.event_name == 'pull_request'")


if __name__ == "__main__":
    unittest.main()
