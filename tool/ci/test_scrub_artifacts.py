"""Self-test for scrub_artifacts.py. Uses a made-up token, never a real one.

Run: python3 -m unittest tool/ci/test_scrub_artifacts.py
Each test must fail when the behavior it covers is broken:
tool/ci/mutation_check_scrub.py breaks the script on purpose, one behavior at
a time, and requires this suite to go red for every mutant.
"""

import base64
import gzip
import io
import os
import re
import subprocess
import sys
import tempfile
import unittest
import urllib.parse
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "scrub_artifacts.py")
# Contains "/", "+" and "=" so the percent-encoded and JSON-escaped forms differ
# from the raw one.
FAKE = ("tok_" + "Qx7/Zp+9Lm2Rt0aVb3Nc5Hd8Fg1Jk4Ws6Ye+Uo/Iq" * 2 + "==")
NAME = "OIDC_CONFORMANCE_TOKEN"


def run(path, *extra, token=FAKE):
    env = dict(os.environ, OIDC_CONFORMANCE_TOKEN=token)
    return subprocess.run(
        [sys.executable, SCRIPT, *extra, path],
        env=env, capture_output=True, text=True,
    )


def b64(data):
    if isinstance(data, str):
        data = data.encode()
    return base64.b64encode(data).decode()


def make_zip(members):
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as z:
        for name, data in members.items():
            z.writestr(name, data)
    return buf.getvalue()


class ScrubTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()

    def write(self, name, data):
        p = os.path.join(self.dir, name)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "wb") as f:
            f.write(data if isinstance(data, bytes) else data.encode())
        return p

    def content(self, p):
        with open(p, "rb") as f:
            return f.read()

    def assertGuardFails(self, p, **kw):
        r = run(p, "--check-only", **kw)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertNotIn(FAKE, r.stdout + r.stderr)

    def assertGuardPasses(self, p, **kw):
        r = run(p, "--check-only", **kw)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    # --- redaction of the forms seen in real logs -------------------------

    def test_redacts_every_form_and_guard_passes(self):
        entry = b64(f"{NAME}={FAKE}")
        other = b64("CI=true")
        text = (
            f"$ ./gradlew assembleDebug -Pdart-defines={other},{entry},{other}\n"
            f"flutter run --dart-define={NAME}={FAKE}\n"
            f"raw {FAKE} again\n"
            f"embedded x{b64(FAKE)}y and {NAME}=\n"
        )
        p = self.write("sub/patrol.log", text)
        r = run(self.dir)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        out = self.content(p).decode()
        for needle in (FAKE, entry, b64(FAKE), "T0lEQ19DT05GT1JNQU5DRV9UT0tFTj0"):
            self.assertNotIn(needle, out)
        self.assertIn("-Pdart-defines=[REDACTED]", out)
        self.assertIn(f"{NAME}=[REDACTED]", out)
        self.assertNotIn(FAKE, r.stdout + r.stderr)

    # --- alignment: each of the three base64 alignments, on its own -------

    def test_token_base64_at_each_alignment_is_found(self):
        # The token alone (no variable name beside it), shifted by 0, 1 and 2
        # bytes. Only the token's own base64 needles can catch these.
        for pad in (0, 1, 2):
            with self.subTest(pad=pad):
                encoded = b64(b"x" * pad + FAKE.encode() + b"tail")
                p = self.write(f"tok{pad}.log", f"before {encoded} after")
                self.assertGuardFails(p)

    def test_token_base64_at_each_alignment_is_redacted(self):
        for pad in (0, 1, 2):
            with self.subTest(pad=pad):
                encoded = b64(b"x" * pad + FAKE.encode() + b"tail")
                p = self.write(f"red{pad}.log", f"before {encoded} after")
                self.assertEqual(run(p).returncode, 0)
                self.assertGuardPasses(p)
                self.assertNotIn(encoded.encode(), self.content(p))

    def test_name_base64_at_each_alignment_is_found(self):
        # The variable name's base64 alone, with the token env empty: the guard
        # must not depend on knowing the token.
        for pad in (0, 1, 2):
            with self.subTest(pad=pad):
                encoded = b64(b"x" * pad + f"{NAME}=".encode() + b"tail")
                p = self.write(f"name{pad}.log", f"a {encoded} b")
                self.assertGuardFails(p, token="")

    # --- other encodings --------------------------------------------------

    def test_percent_encoded_in_both_cases_and_json_escaped_slash(self):
        upper = urllib.parse.quote(FAKE, safe="")
        variants = {
            "upper": upper,
            "lower": re.sub(r"%[0-9A-F]{2}", lambda m: m.group().lower(), upper),
            "json": FAKE.replace("/", chr(92) + "/"),
        }
        for label, text in variants.items():
            with self.subTest(form=label):
                p = self.write(f"{label}.log", f"x {text} y")
                self.assertGuardFails(p)

    def test_name_followed_by_a_value_fails_even_without_a_token(self):
        p = self.write("y.log", f"{NAME}=somethingelse")
        self.assertGuardFails(p, token="")

    # --- containers: gzip, zip, base64 blobs in text ----------------------

    def test_gzip_is_redacted_and_still_valid(self):
        p = self.write("runner.log.gz", gzip.compress(f"a {FAKE} b".encode()))
        self.assertEqual(run(p).returncode, 0)
        self.assertNotIn(FAKE.encode(), gzip.decompress(self.content(p)))

    def test_gzip_without_a_gz_suffix_is_inspected(self):
        p = self.write("runner.dat", gzip.compress(f"a {FAKE} b".encode()))
        self.assertGuardFails(p)

    def test_token_inside_a_zip_fails_the_guard(self):
        p = self.write("logs.zip", make_zip({"a.txt": f"x {FAKE} y"}))
        self.assertGuardFails(p)
        # redaction cannot rewrite a zip, so the normal mode fails too
        self.assertEqual(run(p).returncode, 1)

    def test_clean_zip_passes(self):
        p = self.write("clean.zip", make_zip({"a.txt": "nothing here"}))
        self.assertGuardPasses(p)

    def test_gzip_inside_a_zip_is_inspected(self):
        inner = gzip.compress(f"x {FAKE} y".encode())
        p = self.write("nested.zip", make_zip({"a.log.gz": inner}))
        self.assertGuardFails(p)

    def test_zip_embedded_as_base64_in_html_is_inspected(self):
        # Playwright's HTML report embeds its trace data as
        # data:application/zip;base64,... (D1).
        blob = b64(make_zip({"report.json": f"secret {FAKE}"}))
        html = f'<html><script>var d="data:application/zip;base64,{blob}";</script></html>'
        p = self.write("playwright-report/index.html", html)
        self.assertGuardFails(p)

    def test_clean_zip_embedded_in_html_passes(self):
        blob = b64(make_zip({"report.json": "just test names " * 40}))
        html = f'<html><script>var d="data:application/zip;base64,{blob}";</script></html>'
        p = self.write("playwright-report/index.html", html)
        self.assertGuardPasses(p)

    def test_gzip_embedded_as_base64_in_html_is_inspected(self):
        blob = b64(gzip.compress(f"{os.urandom(48).hex()} payload {FAKE}".encode()))
        p = self.write("r.html", f"<pre>{blob}</pre>")
        self.assertGuardFails(p)

    def test_base64_blob_nested_two_levels_is_inspected(self):
        inner = b64(make_zip({"a": f"x {FAKE}"}))
        outer = b64(make_zip({"b.txt": f"data:application/zip;base64,{inner}"}))
        p = self.write("deep.html", f"<i>{outer}</i>")
        self.assertGuardFails(p)

    # --- what the scanner cannot read must fail, not pass ------------------

    def test_corrupt_zip_fails_the_guard(self):
        p = self.write("bad.zip", b"PK" + bytes([3, 4]) + b"not really a zip archive" * 4)
        self.assertGuardFails(p)

    def test_corrupt_gzip_fails_the_guard(self):
        p = self.write("bad.dat", bytes([0x1F, 0x8B]) + b"not gzip data" * 4)
        self.assertGuardFails(p)

    def test_zip_with_an_unsupported_compression_method_fails_the_guard(self):
        raw = bytearray(make_zip({"a.txt": f"x {FAKE}"}))
        # method field: local header offset 8, central directory entry offset 10
        local = raw.index(b"PK" + bytes([3, 4]))
        raw[local + 8:local + 10] = (99).to_bytes(2, "little")
        central = raw.index(b"PK" + bytes([1, 2]))
        raw[central + 10:central + 12] = (99).to_bytes(2, "little")
        p = self.write("odd.zip", bytes(raw))
        self.assertGuardFails(p)

    def test_unreadable_archive_is_reported_by_name(self):
        p = self.write("bad2.zip", b"PK" + bytes([3, 4]) + b"junk" * 20)
        r = run(p, "--check-only")
        self.assertEqual(r.returncode, 1)
        self.assertIn("unreadable-archive", r.stdout + r.stderr)

    def test_nesting_deeper_than_the_depth_cap_fails_the_guard(self):
        data = make_zip({"leaf.txt": "nothing secret here"})
        for _ in range(8):
            data = make_zip({"inner.zip": data})
        p = self.write("deep.zip", data)
        r = run(p, "--check-only")
        self.assertEqual(r.returncode, 1)
        self.assertIn("depth-limit-exceeded", r.stdout + r.stderr)

    def nested_zip(self, levels):
        data = make_zip({"leaf.txt": "nothing secret here"})
        for _ in range(levels - 1):
            data = make_zip({"inner.zip": data})
        return data

    def test_nesting_of_exactly_the_cap_passes(self):
        # scrub_artifacts.MAX_DEPTH is 5: five nested zips put the leaf at depth 5.
        self.assertGuardPasses(self.write("cap.zip", self.nested_zip(5)))

    def test_nesting_one_past_the_cap_fails(self):
        p = self.write("cap1.zip", self.nested_zip(6))
        r = run(p, "--check-only")
        self.assertEqual(r.returncode, 1)
        self.assertIn("depth-limit-exceeded", r.stdout + r.stderr)

    def test_truncated_gzip_fails_the_guard(self):
        whole = gzip.compress(os.urandom(64).hex().encode() * 8)
        p = self.write("cut.dat", whole[:-12])
        r = run(p, "--check-only")
        self.assertEqual(r.returncode, 1)
        self.assertIn("unreadable-archive", r.stdout + r.stderr)

    def test_unscannable_findings_are_not_called_secret_material(self):
        p = self.write("bad3.zip", b"PK" + bytes([3, 4]) + b"junk" * 20)
        out = run(p, "--check-only")
        text = out.stdout + out.stderr
        self.assertIn("could not be fully scanned", text)
        self.assertNotIn("secret material", text)

    def test_a_real_secret_still_says_secret_material(self):
        p = self.write("leak.log", f"x {FAKE}")
        out = run(p, "--check-only")
        self.assertIn("secret material", out.stdout + out.stderr)

    def test_a_path_list_matching_nothing_fails(self):
        r = run(os.path.join(self.dir, "missing", "*.log"))
        self.assertEqual(r.returncode, 1)
        self.assertIn("no files matched", r.stdout + r.stderr)

    def test_a_path_list_matching_nothing_passes_with_allow_empty(self):
        r = run(os.path.join(self.dir, "missing", "*.log"), "--allow-empty")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_nesting_within_the_cap_passes(self):
        data = make_zip({"leaf.txt": "nothing secret here"})
        for _ in range(3):
            data = make_zip({"inner.zip": data})
        self.assertGuardPasses(self.write("shallow.zip", data))

    # --- plain files ------------------------------------------------------

    def test_guard_fails_when_redaction_is_skipped(self):
        p = self.write("x.log", f"leak {FAKE}")
        self.assertGuardFails(p)

    def test_clean_file_passes_and_is_untouched(self):
        body = f"nothing to see; {NAME}=[REDACTED]\n".encode()
        p = self.write("z.log", body)
        self.assertGuardPasses(p)
        self.assertEqual(self.content(p), body)

    def test_binary_file_with_token_is_redacted(self):
        p = self.write("shot.png", b"\x89PNG\r\n" + FAKE.encode() + b"\x00\x01")
        self.assertEqual(run(p).returncode, 0)
        self.assertNotIn(FAKE.encode(), self.content(p))


CODE = "SplxlOBeZQQYbYS6WxSbIA"
STATE = "af0ifjsldkj-state"
JWT = "eyJhbGciOiJSUzI1NiJ9.eyJzdWIiOiIyNDgyODkifQ.c2lnbmF0dXJlLWJ5dGVz"
SECRETS = (CODE, STATE, JWT, "refresh-8xLOxBtZp8", "verifier-dBjftJeZ4CVP")

# One line for each way a log carries a link or a sign-in parameter.
LINKED = f"""redirect https://app.example.com/cb?code={CODE}&state={STATE} ok
intent dat=com.example.app:/oauth2redirect?state={STATE}&code={CODE}
fragment https://app.example.com/#access_token={JWT}&token_type=Bearer
encoded url=https%3A%2F%2Fa.example%2Fcb%3Fcode%3D{CODE}%26state%3D{STATE}
relative GET /cb?code={CODE}&state={STATE} HTTP/1.1
escaped {{"u":"https:\\/\\/a.example\\/cb?code={CODE}\\u0026state={STATE}"}}
body code={CODE}&redirect_uri=x&code_verifier=verifier-dBjftJeZ4CVP
json {{"refresh_token":"refresh-8xLOxBtZp8","id_token":"{JWT}"}}
header Authorization: Bearer {JWT}
"""

# What a diagnostic log holds that must survive.
KEPT = """OIDC_E2E_EVENT {"event":"warning","code":"deferredCancelTimedOut"}
app<com.apple.SafariViewService state=running-active
file:///Users/runner/work/a.dart:12:7 https://a.example/docs#section
#0      main (package:oidc/oidc.dart:1:2)
"""


class LinkTest(ScrubTest):
    def test_links_and_sign_in_parameters_are_masked(self):
        for name in ("a.log", "b.json", "c.txt", "d.jsonl", "e.xml"):
            p = self.write(name, LINKED)
            r = run(p)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            out = self.content(p).decode()
            for secret in SECRETS:
                self.assertNotIn(secret, out, name)
            self.assertIn("redirect https://app.example.com/cb?[REDACTED] ok", out)
            self.assertIn("com.example.app:/oauth2redirect?[REDACTED]", out)

    def test_each_pattern_masks_a_line_no_other_pattern_covers(self):
        opaque = "mF9.B5f4-3kqXhwEexample"
        for line, masked in (
            (f"Authorization: Bearer {opaque}", "Authorization: Bearer [REDACTED]"),
            (f"got {JWT} back", "got [REDACTED] back"),
            ("body state=abc&x=1", "body state=[REDACTED]&x=1"),
            ("body code=abc&x=1", "body code=[REDACTED]&x=1"),
            (f"body code={CODE}", "body code=[REDACTED]"),
            (f'sent "state={STATE}" on', 'sent "state=[REDACTED]" on'),
            (f"body nonce={STATE}\nnext", "body nonce=[REDACTED]\nnext"),
        ):
            p = self.write("one.log", line)
            self.assertEqual(run(p).returncode, 0, line)
            self.assertEqual(self.content(p).decode(), masked)

    def test_the_log_kept_across_an_adb_reset_is_masked(self):
        p = self.write("logcat-android-network.txt.after-reset", LINKED)
        self.assertEqual(run(p).returncode, 0)
        self.assertNotIn(CODE, self.content(p).decode())

    def test_a_gzipped_log_is_masked(self):
        p = self.write("runner.log.gz", gzip.compress(LINKED.encode()))
        self.assertEqual(run(p).returncode, 0)
        out = gzip.decompress(self.content(p)).decode()
        for secret in SECRETS:
            self.assertNotIn(secret, out)

    def test_the_guard_fails_on_a_link_that_is_left(self):
        for line in LINKED.splitlines():
            for p in (self.write("g.log", line),
                      self.write("g.log.gz", gzip.compress(line.encode()))):
                r = run(p, "--check-only")
                self.assertEqual(r.returncode, 1, line)
                self.assertIn("link-or-sign-in-parameter", r.stdout)
                for secret in SECRETS:
                    self.assertNotIn(secret, r.stdout + r.stderr)

    def test_other_diagnostics_are_left_alone(self):
        p = self.write("k.log", KEPT)
        self.assertEqual(run(p).returncode, 0)
        self.assertEqual(self.content(p).decode(), KEPT)

    def test_scrubbing_twice_changes_nothing(self):
        p = self.write("t.log", LINKED)
        run(p)
        once = self.content(p)
        self.assertEqual(run(p).returncode, 0)
        self.assertEqual(self.content(p), once)

    def test_html_reports_are_not_rewritten(self):
        p = self.write("report.html", LINKED)
        self.assertEqual(run(p).returncode, 0)
        self.assertEqual(self.content(p).decode(), LINKED)


if __name__ == "__main__":
    unittest.main()
