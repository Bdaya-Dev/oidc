"""Runs the CI Gradle init script and the example's version pin in real Gradle.

The fixtures resolve from a local directory or a local HTTP server, so nothing
is downloaded from the internet.
"""

import http.server
import json
import os
import pathlib
import shutil
import subprocess
import tempfile
import textwrap
import threading
import unittest

REPO = pathlib.Path(__file__).resolve().parents[2]
INIT = REPO / "tool/ci/gradle/ci-repositories.init.gradle"
PIN = REPO / "packages/oidc/example/android/pin-dynamic-versions.gradle"
JAR = "android-all-instrumented-13-robolectric-9030017-i7.jar"


# CI_GRADLE points at another Gradle, such as the example app's wrapper.
GRADLE = os.environ.get("CI_GRADLE") or shutil.which("gradle")


class Server:
    """A Maven repository over HTTP that answers 429 to the first requests."""

    def __init__(self, directory, rejected):
        self.requests = []
        server = self

        class Handler(http.server.SimpleHTTPRequestHandler):
            def __init__(self, *args, **kwargs):
                super().__init__(*args, directory=str(directory), **kwargs)

            def send_head(self):
                server.requests.append(self.path)
                if len(server.requests) <= rejected:
                    self.send_error(429)
                    return None
                return super().send_head()

            def log_message(self, *args):
                pass

        self.http = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.http.server_address[1]}/"
        threading.Thread(target=self.http.serve_forever, daemon=True).start()

    def close(self):
        self.http.shutdown()
        self.http.server_close()


def publish(repository, group, name, version):
    """Writes a jar-only module into a directory laid out as a Maven repository."""
    module = repository / group.replace(".", "/") / name
    (module / version).mkdir(parents=True)
    (module / version / f"{name}-{version}.pom").write_text(
        f"<project><modelVersion>4.0.0</modelVersion><groupId>{group}</groupId>"
        f"<artifactId>{name}</artifactId><version>{version}</version></project>")
    (module / version / f"{name}-{version}.jar").write_bytes(b"")
    (module / "maven-metadata.xml").write_text(
        f"<metadata><groupId>{group}</groupId><artifactId>{name}</artifactId>"
        f"<versioning><versions><version>{version}</version></versions>"
        "</versioning></metadata>")


# Always runs in CI, so a runner without Gradle fails instead of skipping.
@unittest.skipUnless(GRADLE or os.environ.get("CI"),
                     "gradle is not on PATH")
class InitScript(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        self.addCleanup(tmp.cleanup)
        self.root = pathlib.Path(tmp.name)
        self.repository = self.root / "repository"
        publish(self.repository, "androidx.test", "runner", "1.2.0")

    def serve(self, rejected=0):
        server = Server(self.repository, rejected)
        self.addCleanup(server.close)
        return server

    def gradle(self, build, task, name="fixture", offline=False):
        project = self.root / "project"
        project.mkdir()
        (project / "settings.gradle").write_text(f"rootProject.name = '{name}'\n")
        (project / "build.gradle").write_text(textwrap.dedent(build))
        # A home of its own, so no run resolves from another run's cache.
        command = [GRADLE, "--no-daemon", "--quiet",
                   "--gradle-user-home", str(self.root / "home"),
                   "--init-script", str(INIT), task]
        if offline:
            command.append("--offline")
        # Short backoff: the six tries the script asks for wait 31x this long.
        environment = dict(os.environ, CI_REPOSITORY_BACKOFF_MS="20")
        return subprocess.run(command, cwd=project, capture_output=True,
                              text=True, timeout=600, env=environment)

    def resolve(self, *urls, version="1.2.0"):
        repositories = "".join(
            f"    maven {{ url = '{u}'; allowInsecureProtocol = true }}\n" for u in urls)
        return (f"repositories {{\n{repositories}}}\n"
                "configurations { probe }\n"
                f"dependencies {{ probe 'androidx.test:runner:{version}' }}\n"
                "tasks.register('resolve') {\n"
                "    def files = configurations.probe\n"
                "    doLast { println files.files*.name }\n"
                "}\n")

    def test_a_rate_limited_repository_is_retried(self):
        server = self.serve(rejected=4)
        done = self.gradle(self.resolve(server.url), "resolve")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("runner-1.2.0.jar", done.stdout)

    def test_the_retries_are_bounded(self):
        server = self.serve(rejected=1000)
        done = self.gradle(self.resolve(server.url), "resolve")
        self.assertNotEqual(done.returncode, 0, done.stdout)
        self.assertEqual(len(server.requests), 6, server.requests)

    # Why no mirror is listed beside Maven Central: Gradle does not move on to
    # the next repository when one keeps answering 429.
    def test_a_rate_limited_repository_does_not_fall_through(self):
        limited = self.serve(rejected=1000)
        healthy = self.serve()
        done = self.gradle(self.resolve(limited.url, healthy.url), "resolve")
        self.assertNotEqual(done.returncode, 0, done.stdout)
        self.assertEqual(healthy.requests, [])

    def test_a_dynamic_version_fails_the_build(self):
        build = self.resolve(self.repository.as_uri(), version="1.2+")
        done = self.gradle(build, "resolve")
        self.assertNotEqual(done.returncode, 0, done.stdout)

    def test_the_pin_resolves_the_dynamic_version(self):
        build = (f"apply from: '{PIN.as_posix()}'\n"
                 + self.resolve(self.repository.as_uri(), version="1.2+"))
        done = self.gradle(build, "resolve")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("runner-1.2.0.jar", done.stdout)

    def test_robolectric_gets_its_jar_from_gradle_and_stays_offline(self):
        publish(self.repository, "org.robolectric", "android-all-instrumented",
                "13-robolectric-9030017-i7")
        build = f"""\
            plugins {{ id 'java' }}
            repositories {{ maven {{ url = '{self.repository.as_uri()}' }} }}
            tasks.register('report') {{
                def test = tasks.named('test').get()
                dependsOn test.taskDependencies
                doLast {{
                    def properties = test.systemProperties
                    println properties['robolectric.offline']
                    def directory = new File(properties['robolectric.dependency.dir'])
                    println directory.list().join(',')
                }}
            }}
            """
        done = self.gradle(build, "report", name="oidc_android")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(done.stdout.split()[-2:], ["true", JAR])

    def test_every_download_is_recorded(self):
        server = self.serve()
        log = self.root / "downloads.jsonl"
        build = self.resolve(server.url)
        os.environ["CI_DOWNLOAD_LOG"] = str(log)
        self.addCleanup(os.environ.pop, "CI_DOWNLOAD_LOG")
        done = self.gradle(build, "resolve")
        self.assertEqual(done.returncode, 0, done.stderr)
        urls = [json.loads(line)["url"] for line in log.read_text().splitlines()]
        self.assertIn(server.url + "androidx/test/runner/1.2.0/runner-1.2.0.jar", urls)


if __name__ == "__main__":
    unittest.main()
