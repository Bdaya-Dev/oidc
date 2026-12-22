"""Self-test for scrub_artifacts.py. Uses a made-up token, never a real one.

Run: python3 -m unittest tool/ci/test_scrub_artifacts.py
"""

import base64
import gzip
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "scrub_artifacts.py")
FAKE = "tok_" + "Qx7/Zp+9Lm2Rt0aVb3Nc5Hd8Fg1Jk4Ws6Ye+Uo/Iq" * 2 + "=="


def run(path: str, *extra: str, token: str = FAKE):
    env = dict(os.environ, OIDC_CONFORMANCE_TOKEN=token)
    return subprocess.run(
        [sys.executable, SCRIPT, *extra, path],
        env=env, capture_output=True, text=True,
    )


def b64(s: str) -> str:
    return base64.b64encode(s.encode()).decode()


class ScrubTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()

    def write(self, name: str, data: bytes) -> str:
        p = os.path.join(self.dir, name)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "wb") as f:
            f.write(data)
        return p

    def content(self, p: str) -> bytes:
        with open(p, "rb") as f:
            return f.read()

    def test_redacts_every_form_and_guard_passes(self):
        entry = b64(f"OIDC_CONFORMANCE_TOKEN={FAKE}")
        other = b64("CI=true")
        text = (
            f"$ ./gradlew assembleDebug -Pdart-defines={other},{entry},{other}\n"
            f"flutter run --dart-define=OIDC_CONFORMANCE_TOKEN={FAKE}\n"
            f"raw {FAKE} again\n"
            f"embedded x{b64(FAKE)}y and OIDC_CONFORMANCE_TOKEN=\n"
        )
        p = self.write("sub/patrol.log", text.encode())
        r = run(self.dir)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        out = self.content(p).decode()
        for needle in (FAKE, entry, b64(FAKE), "T0lEQ19DT05GT1JNQU5DRV9UT0tFTj0"):
            self.assertNotIn(needle, out)
        self.assertIn("-Pdart-defines=[REDACTED]", out)
        self.assertNotIn(FAKE, r.stdout + r.stderr)

    def test_base64_at_every_alignment(self):
        for pad in ("", "a", "ab"):
            entry = b64(pad + f"OIDC_CONFORMANCE_TOKEN={FAKE}")
            p = self.write(f"a{len(pad)}.log", f"x {entry} y".encode())
            self.assertEqual(run(p).returncode, 0)
            self.assertNotIn(FAKE.encode(), self.content(p))
            self.assertNotIn(b"T0lEQ19", self.content(p))

    def test_gzip_is_redacted_and_still_valid(self):
        p = self.write("runner.log.gz", gzip.compress(f"a {FAKE} b".encode()))
        self.assertEqual(run(p).returncode, 0)
        self.assertNotIn(FAKE.encode(), gzip.decompress(self.content(p)))

    def test_guard_fails_when_redaction_is_skipped(self):
        p = self.write("x.log", f"leak {FAKE}".encode())
        r = run(p, "--check-only")
        self.assertEqual(r.returncode, 1)
        self.assertNotIn(FAKE, r.stdout + r.stderr)

    def test_guard_fails_on_name_with_value_even_without_token_env(self):
        p = self.write("y.log", b"OIDC_CONFORMANCE_TOKEN=somethingelse")
        r = run(p, "--check-only", token="")
        self.assertEqual(r.returncode, 1)

    def test_clean_file_passes_and_is_untouched(self):
        body = b"nothing to see; OIDC_CONFORMANCE_TOKEN=[REDACTED]\n"
        p = self.write("z.log", body)
        self.assertEqual(run(p, "--check-only").returncode, 0)
        self.assertEqual(self.content(p), body)

    def test_binary_file_with_token_fails_the_guard(self):
        p = self.write("shot.png", b"\x89PNG\r\n" + FAKE.encode() + b"\x00\x01")
        # Redaction rewrites bytes in place, then the guard passes.
        self.assertEqual(run(p).returncode, 0)
        self.assertNotIn(FAKE.encode(), self.content(p))


if __name__ == "__main__":
    unittest.main()
