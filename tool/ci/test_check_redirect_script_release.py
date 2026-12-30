import contextlib
import io
import os
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import check_redirect_script_release as gate  # noqa: E402

CORE = "oidc_web_core"
WEB = "oidc_web"


class CheckRedirectScriptReleaseTest(unittest.TestCase):
    """A repository in which `oidc_web_core` 1.0.0, without the script, and
    `oidc_web` 1.0.0 are released."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(directory.name)
        self.git("init", "-q")
        self.pubspec(CORE, "version: 1.0.0\n")
        self.pubspec(WEB, self.web("1.0.0", "^1.0.0"))
        self.commit()
        self.git("tag", f"{CORE}-v1.0.0")
        self.git("tag", f"{WEB}-v1.0.0")

    def git(self, *args):
        subprocess.run(
            ["git", "-c", "user.name=t", "-c", "user.email=t@t", *args],
            check=True,
            capture_output=True,
        )

    def pubspec(self, package, content):
        os.makedirs(f"packages/{package}/lib", exist_ok=True)
        with open(f"packages/{package}/pubspec.yaml", "w") as file:
            file.write(content)

    def web(self, version, constraint):
        return f"version: {version}\ndependencies:\n  {CORE}: {constraint}\n"

    def add_script(self):
        with open(f"packages/{CORE}/{gate.FILE}", "w") as file:
            file.write("//\n")

    def commit(self):
        self.git("add", "-A")
        self.git("commit", "-qm", "c", "--allow-empty")

    def run_gate(self):
        self.commit()
        with contextlib.redirect_stdout(io.StringIO()):
            return gate.main()

    def test_nothing_to_release(self):
        self.assertEqual(self.run_gate(), 0)

    def test_web_released_alone(self):
        self.add_script()
        self.pubspec(WEB, self.web("1.1.0", "^1.0.0"))
        self.assertEqual(self.run_gate(), 1)

    def test_both_released_with_the_old_constraint(self):
        self.add_script()
        self.pubspec(CORE, "version: 1.1.0\n")
        self.pubspec(WEB, self.web("1.1.0", "^1.0.0"))
        self.assertEqual(self.run_gate(), 1)

    def test_both_released_with_the_raised_constraint(self):
        self.add_script()
        self.pubspec(CORE, "version: 1.1.0\n")
        self.pubspec(WEB, self.web("1.1.0", "^1.1.0"))
        self.assertEqual(self.run_gate(), 0)

    def test_web_released_after_a_core_that_has_the_script(self):
        self.add_script()
        self.pubspec(CORE, "version: 1.1.0\n")
        self.commit()
        self.git("tag", f"{CORE}-v1.1.0")
        self.pubspec(WEB, self.web("1.1.0", "^1.1.0"))
        self.assertEqual(self.run_gate(), 0)

    def test_a_constraint_on_a_version_that_is_not_there(self):
        self.add_script()
        self.pubspec(WEB, self.web("1.1.0", "^9.0.0"))
        self.assertEqual(self.run_gate(), 1)


if __name__ == "__main__":
    unittest.main()
