"""Self-test for scrub_host_identity.py. Uses a made-up user, never a real one.

Run: python3 -m unittest tool/ci/test_scrub_host_identity.py
"""

import gzip
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "scrub_host_identity.py")
HOME = "/Users/zqxuser"
USER = "zqxuser"


def run(*args, home=HOME, user=USER):
    env = dict(os.environ, HOST_HOME=home, HOST_USER=user)
    return subprocess.run([sys.executable, SCRIPT, *args], env=env, capture_output=True, text=True)


class ScrubHostIdentityTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)

    def path(self, name, data):
        p = os.path.join(self.dir.name, name)
        with open(p, "wb") as f:
            f.write(data)
        return p

    def test_redacts_home_and_user_in_text_and_gz(self):
        lcov = self.path("c.info", f"SF:{HOME}/actions-runners/oidc/_work/oidc/oidc/packages/a.dart\n".encode())
        log = self.path("l.log.gz", gzip.compress(f"owner {USER} ran {HOME}/x\n".encode()))
        r = run(self.dir.name)
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertEqual(
            open(lcov, "rb").read(),
            b"SF:/Users/runner/actions-runners/oidc/_work/oidc/oidc/packages/a.dart\n",
        )
        self.assertEqual(gzip.decompress(open(log, "rb").read()), b"owner runner ran /Users/runner/x\n")
        self.assertNotIn(USER, r.stdout)

    def test_username_only_as_a_whole_word(self):
        p = self.path("n.txt", f"{USER}nfwela x{USER} {USER}.example\n".encode())
        r = run(p)
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertEqual(open(p, "rb").read(), f"{USER}nfwela x{USER} runner.example\n".encode())

    def test_binary_files_are_checked_not_rewritten(self):
        p = self.path("shot.png", b"\x89PNG" + HOME.encode())
        r = run(p)
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertEqual(open(p, "rb").read(), b"\x89PNG" + HOME.encode())

    def test_check_only_fails_without_rewriting(self):
        p = self.path("m.txt", f"{HOME}\n".encode())
        r = run("--check-only", p)
        self.assertEqual(r.returncode, 1)
        self.assertEqual(open(p, "rb").read(), f"{HOME}\n".encode())

    def test_fails_when_no_path_matches_a_file(self):
        r = run(os.path.join(self.dir.name, "nothing-*.log"))
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn("matched", r.stdout)

    def test_allow_empty_passes_when_no_path_matches(self):
        r = run("--allow-empty", os.path.join(self.dir.name, "nothing-*.log"))
        self.assertEqual(r.returncode, 0, r.stdout)

    def test_log_never_names_the_home_path(self):
        # The files sit under the "home" itself, so a log line that printed a
        # path as given would contain it.
        home = os.path.realpath(self.dir.name)
        p = self.path("h.txt", f"{home}/x\n".encode())
        r = run(p, home=home)
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn("h.txt", r.stdout)
        self.assertNotIn(home, r.stdout)

    @unittest.skipIf(os.name == "nt" or os.geteuid() == 0, "needs a POSIX non-root user")
    def test_unreadable_file_is_a_finding_and_its_path_stays_out_of_the_log(self):
        home = os.path.realpath(self.dir.name)
        p = self.path("locked.log", b"x")
        os.chmod(p, 0)
        self.addCleanup(os.chmod, p, 0o600)
        r = run(p, home=home)
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn("cannot read locked.log: PermissionError", r.stdout)
        self.assertNotIn(home, r.stdout)

    def test_refuses_to_run_without_identity(self):
        p = self.path("m.txt", b"x")
        self.assertEqual(run(p, home="", user=USER).returncode, 2)
        self.assertEqual(run(p, home=HOME, user="").returncode, 2)


if __name__ == "__main__":
    unittest.main()
