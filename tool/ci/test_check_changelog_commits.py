"""Self-test for check_changelog_commits.py.

Run: python3 -m unittest tool/ci/test_check_changelog_commits.py
"""

import os
import subprocess
import sys
import tempfile
import unittest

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

    def run_script(self):
        return subprocess.run(
            [sys.executable, os.path.join(HERE, "check_changelog_commits.py"), "main", "HEAD"],
            cwd=self.root,
            capture_output=True,
            text=True,
        )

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


if __name__ == "__main__":
    unittest.main()
