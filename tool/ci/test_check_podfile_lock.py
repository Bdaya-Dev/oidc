"""Self-test for check_podfile_lock.py.

Run: python3 -m unittest tool/ci/test_check_podfile_lock.py
"""

import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "check_podfile_lock.py")

# The shape `pod install` writes for the example with Swift Package Manager off.
COCOAPODS_LOCK = """\
PODS:
  - Flutter (1.0.0)
  - oidc_darwin (0.0.1):
    - Flutter
    - FlutterMacOS
  - patrol_plus (0.0.1):
    - Flutter
  - "GoogleUtilities/Environment (7.13.0)"

DEPENDENCIES:
  - Flutter (from `Flutter`)
  - oidc_darwin (from `.symlinks/plugins/oidc_darwin/darwin`)
  - patrol_plus (from `.symlinks/plugins/patrol_plus/darwin`)

EXTERNAL SOURCES:
  Flutter:
    :path: Flutter
  oidc_darwin:
    :path: ".symlinks/plugins/oidc_darwin/darwin"
  patrol_plus:
    :path: ".symlinks/plugins/patrol_plus/darwin"

SPEC CHECKSUMS:
  Flutter: abc
  oidc_darwin: def

PODFILE CHECKSUM: 123

COCOAPODS: 1.16.2
"""

# With Swift Package Manager on, oidc_darwin is built through SwiftPM and only
# patrol_plus (no SwiftPM support) is left in the lock file.
SWIFTPM_LOCK = """\
PODS:
  - Flutter (1.0.0)
  - patrol_plus (0.0.1):
    - Flutter

EXTERNAL SOURCES:
  Flutter:
    :path: Flutter
  patrol_plus:
    :path: ".symlinks/plugins/patrol_plus/darwin"

COCOAPODS: 1.16.2
"""


class CheckPodfileLockTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)

    def lock(self, text):
        p = os.path.join(self.dir.name, "Podfile.lock")
        with open(p, "w", encoding="utf-8") as f:
            f.write(text)
        return p

    def run_script(self, *args):
        return subprocess.run([sys.executable, SCRIPT, *args], capture_output=True, text=True)

    def test_cocoapods_build_passes(self):
        r = self.run_script(self.lock(COCOAPODS_LOCK), "oidc_darwin")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("oidc_darwin installed from their podspecs", r.stdout)

    def test_several_plugins(self):
        r = self.run_script(self.lock(COCOAPODS_LOCK), "oidc_darwin", "patrol_plus")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_swiftpm_build_fails_and_names_the_plugin(self):
        r = self.run_script(self.lock(SWIFTPM_LOCK), "oidc_darwin")
        self.assertEqual(r.returncode, 1)
        self.assertIn("::error::", r.stdout)
        self.assertIn("oidc_darwin is not under PODS", r.stdout)

    def test_pod_from_elsewhere_fails(self):
        text = COCOAPODS_LOCK.replace(
            ':path: ".symlinks/plugins/oidc_darwin/darwin"', ":path: ../somewhere/else"
        )
        r = self.run_script(self.lock(text), "oidc_darwin")
        self.assertEqual(r.returncode, 1)
        self.assertIn("not its plugin podspec", r.stdout)

    def test_pod_without_external_source_fails(self):
        text = COCOAPODS_LOCK.replace(
            '  oidc_darwin:\n    :path: ".symlinks/plugins/oidc_darwin/darwin"\n', ""
        )
        r = self.run_script(self.lock(text), "oidc_darwin")
        self.assertEqual(r.returncode, 1)
        self.assertIn("no EXTERNAL SOURCES", r.stdout)

    def test_a_dependency_line_does_not_count_as_a_pod(self):
        # "    - oidc_darwin" nested under another pod is a dependency, not a pod.
        text = SWIFTPM_LOCK.replace("    - Flutter\n", "    - Flutter\n    - oidc_darwin\n")
        r = self.run_script(self.lock(text), "oidc_darwin")
        self.assertEqual(r.returncode, 1)

    def test_missing_file_exit_2(self):
        r = self.run_script(os.path.join(self.dir.name, "nope.lock"), "oidc_darwin")
        self.assertEqual(r.returncode, 2)

    def test_no_pods_section_exit_2(self):
        r = self.run_script(self.lock("COCOAPODS: 1.16.2\n"), "oidc_darwin")
        self.assertEqual(r.returncode, 2)

    def test_usage_exit_2(self):
        self.assertEqual(self.run_script().returncode, 2)
        self.assertEqual(self.run_script(self.lock(COCOAPODS_LOCK)).returncode, 2)


if __name__ == "__main__":
    unittest.main()
