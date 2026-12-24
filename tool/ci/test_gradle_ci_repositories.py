"""Runs the CI Gradle init script and the example's version pin in real Gradle.

The fixture resolves from a local Maven repository, so nothing is downloaded.
"""

import json
import os
import pathlib
import shutil
import subprocess
import tempfile
import textwrap
import unittest

REPO = pathlib.Path(__file__).resolve().parents[2]
INIT = REPO / "tool/ci/gradle/ci-repositories.init.gradle"
PIN = REPO / "packages/oidc/example/android/pin-dynamic-versions.gradle"
MIRROR = "https://maven-central.storage-download.googleapis.com/maven2/"


# Always runs in CI, so a runner without Gradle fails instead of skipping.
@unittest.skipUnless(shutil.which("gradle") or os.environ.get("CI"),
                     "gradle is not on PATH")
class InitScript(unittest.TestCase):
    def gradle(self, build, task):
        tmp = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        self.addCleanup(tmp.cleanup)
        root = pathlib.Path(tmp.name)
        library = root / "repo/androidx/test/runner"
        (library / "1.2.0").mkdir(parents=True)
        (library / "1.2.0/runner-1.2.0.pom").write_text(
            "<project><modelVersion>4.0.0</modelVersion><groupId>androidx.test"
            "</groupId><artifactId>runner</artifactId><version>1.2.0</version></project>")
        (library / "1.2.0/runner-1.2.0.jar").write_bytes(b"")
        (library / "maven-metadata.xml").write_text(
            "<metadata><groupId>androidx.test</groupId><artifactId>runner</artifactId>"
            "<versioning><versions><version>1.2.0</version></versions></versioning></metadata>")
        (root / "settings.gradle").write_text(
            "pluginManagement { repositories { mavenCentral() } }\n"
            "rootProject.name = 'fixture'\n")
        (root / "build.gradle").write_text(textwrap.dedent(build))
        return subprocess.run(
            [shutil.which("gradle"), "--no-daemon", "--quiet", "--offline",
             "--init-script", str(INIT), task],
            cwd=root, capture_output=True, text=True, timeout=600)

    def test_central_and_robolectric_use_the_mirror(self):
        done = self.gradle("""\
            plugins { id 'java' }
            buildscript { repositories { mavenCentral() } }
            repositories {
                mavenCentral()
                maven { url = 'https://repo1.maven.org/maven2' }
                maven { url = 'https://example.invalid/other' }
            }
            tasks.register('report') {
                def urls = (buildscript.repositories + repositories)*.url*.toString()
                def properties = tasks.named('test').get().systemProperties
                def robolectric = properties['robolectric.dependency.repo.url']
                doLast {
                    println groovy.json.JsonOutput.toJson(
                        [urls: urls, robolectric: robolectric])
                }
            }
            """, "report")
        self.assertEqual(done.returncode, 0, done.stderr)
        report = json.loads(done.stdout.strip().splitlines()[-1])
        self.assertEqual(report["urls"],
                         [MIRROR, MIRROR, MIRROR, "https://example.invalid/other"])
        self.assertEqual(report["robolectric"], MIRROR)

    DYNAMIC = """\
        repositories { maven { url = uri('repo') } }
        configurations { probe }
        dependencies { probe 'androidx.test:runner:1.2+' }
        tasks.register('resolve') {
            def files = configurations.probe
            doLast { println files.files*.name }
        }
        """

    def test_a_dynamic_version_fails_the_build(self):
        done = self.gradle(self.DYNAMIC, "resolve")
        self.assertNotEqual(done.returncode, 0, done.stdout)

    def test_the_pin_resolves_the_dynamic_version(self):
        done = self.gradle(f"apply from: '{PIN.as_posix()}'\n"
                           + textwrap.dedent(self.DYNAMIC), "resolve")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("runner-1.2.0.jar", done.stdout)


if __name__ == "__main__":
    unittest.main()
