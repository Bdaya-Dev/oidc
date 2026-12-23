"""Self-test for tool/ci/android_manifest_redirects.py.

Run from the repository root:
  python3 -m unittest tool/ci/test_android_manifest_redirects.py
"""

from __future__ import annotations

import os
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(__file__))

import android_manifest_redirects as amr  # noqa: E402

SCRIPT = os.path.join(os.path.dirname(__file__), "android_manifest_redirects.py")

MANIFEST = """<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="com.bdayadev.oidc.example">
  <application>
    <activity android:name="com.bdayadev.oidc.example.MainActivity" android:exported="true">
      <intent-filter>
        <action android:name="android.intent.action.MAIN" />
        <category android:name="android.intent.category.LAUNCHER" />
      </intent-filter>
    </activity>
    <activity android:name="com.bdayadev.oidc_android.OidcRedirectActivity" android:exported="true">
      <intent-filter>
        <action android:name="android.intent.action.VIEW" />
        <category android:name="android.intent.category.DEFAULT" />
        <category android:name="android.intent.category.BROWSABLE" />
        <data android:scheme="com.bdayadev.oidc.example" />
        <data android:scheme="https" android:host="rp.example" android:pathPrefix="/cb" />
      </intent-filter>
    </activity>
  </application>
</manifest>
"""


class RedirectsTest(unittest.TestCase):
    def test_finds_the_activity_and_its_schemes(self) -> None:
        r = amr.redirects(MANIFEST, "OidcRedirectActivity")
        self.assertEqual(len(r["activities"]), 1)
        act = r["activities"][0]
        self.assertEqual(act["name"], "com.bdayadev.oidc_android.OidcRedirectActivity")
        self.assertEqual(act["exported"], "true")
        self.assertEqual(
            act["intent_filters"][0]["data"],
            [
                {"scheme": "com.bdayadev.oidc.example"},
                {"scheme": "https", "host": "rp.example", "pathPrefix": "/cb"},
            ],
        )
        self.assertIn(
            "android.intent.category.BROWSABLE",
            act["intent_filters"][0]["categories"],
        )

    def test_finds_an_alias_that_targets_the_activity(self) -> None:
        manifest = MANIFEST.replace(
            "  </application>",
            """    <activity-alias android:name="com.bdayadev.oidc.example.LegacyRedirect"
        android:targetActivity="com.bdayadev.oidc_android.OidcRedirectActivity"
        android:exported="true">
      <intent-filter>
        <action android:name="android.intent.action.VIEW" />
        <data android:scheme="legacy.scheme" />
      </intent-filter>
    </activity-alias>
  </application>""",
        )
        r = amr.redirects(manifest, "OidcRedirectActivity")
        self.assertEqual(len(r["activities"]), 2)
        alias = r["activities"][1]
        self.assertEqual(alias["name"], "com.bdayadev.oidc.example.LegacyRedirect")
        self.assertEqual(alias["alias_of"], "com.bdayadev.oidc_android.OidcRedirectActivity")
        self.assertEqual(alias["intent_filters"][0]["data"], [{"scheme": "legacy.scheme"}])
        self.assertNotIn("alias_of", r["activities"][0])

    def test_reports_no_activity(self) -> None:
        r = amr.redirects(MANIFEST, "NoSuchActivity")
        self.assertEqual(r["activities"], [])

    def test_command_line_exit_codes(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            good = os.path.join(d, "m.xml")
            with open(good, "w", encoding="utf-8") as f:
                f.write(MANIFEST)
            bad = os.path.join(d, "bad.xml")
            with open(bad, "w", encoding="utf-8") as f:
                f.write("A: android:name(0x01010003)=\"x\"")

            def run(*args: str) -> int:
                return subprocess.run(
                    [sys.executable, SCRIPT, *args], capture_output=True, check=False
                ).returncode

            self.assertEqual(run(good), 0)
            self.assertEqual(run(good, "--activity-suffix", "Nope"), 1)
            self.assertEqual(run(bad), 1)
            self.assertEqual(run(), 64)


if __name__ == "__main__":
    unittest.main()
