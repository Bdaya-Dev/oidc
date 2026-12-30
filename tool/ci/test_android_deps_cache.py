"""Tests that main gets the Android dependency cache whatever tests.yaml does."""

import os
import pathlib
import re
import subprocess
import tempfile
import unittest

import yaml

REPO = pathlib.Path(__file__).resolve().parents[2]
ACTION = "./.github/actions/android_deps_cache"
ACTION_FILE = ".github/actions/android_deps_cache/action.yaml"


def load(path):
    return yaml.safe_load((REPO / path).read_text(encoding="utf-8"))


FILL = load(".github/workflows/android_deps_cache.yaml")
TESTS = load(".github/workflows/tests.yaml")
CACHE = load(ACTION_FILE)
FILL_STEPS = FILL["jobs"]["fill"]["steps"]
ANDROID_STEPS = TESTS["jobs"]["android"]["steps"]


def operations(steps):
    return [s["with"]["operation"] for s in steps if s.get("uses") == ACTION]


class OneDefinition(unittest.TestCase):
    def test_the_key_is_written_in_the_action_only(self):
        holders = [
            path.relative_to(REPO).as_posix()
            for path in (REPO / ".github").rglob("*.y*ml")
            if "android-deps-v" in path.read_text(encoding="utf-8")
        ]
        self.assertEqual(holders, [ACTION_FILE])

    def test_both_jobs_use_the_action(self):
        self.assertEqual(operations(ANDROID_STEPS), ["restore", "save"])
        self.assertEqual(operations(FILL_STEPS), ["lookup", "restore", "save"])

    # actions/cache matches an entry by its paths as well as its key.
    def test_the_saved_paths_are_the_restored_ones(self):
        paths = [
            s["with"]["path"]
            for s in CACHE["runs"]["steps"]
            if str(s.get("uses", "")).startswith("actions/cache/")
        ]
        self.assertEqual(len(paths), 2)
        self.assertEqual(paths[0], paths[1])

    def test_both_jobs_build_with_the_same_tools(self):
        def versions(steps):
            java = [s["with"]["java-version"] for s in steps
                    if str(s.get("uses", "")).startswith("actions/setup-java@")]
            patrol = [version for s in steps for version in re.findall(
                r"activate patrol_cli_plus (\S+)", str(s.get("run", "")))]
            return java, patrol

        java, patrol = versions(FILL_STEPS)
        self.assertTrue(java and patrol)
        self.assertEqual((java, patrol), versions(ANDROID_STEPS))


class NoPartialSet(unittest.TestCase):
    """What keeps a partial set, or a branch's set, out of the cache."""

    def save_steps(self):
        return {s["name"]: s for s in CACHE["runs"]["steps"]}

    def test_only_main_saves(self):
        guard = self.save_steps()["Save the Android dependency caches"]["if"]
        self.assertIn("github.ref == 'refs/heads/main'", guard)
        self.assertIn("steps.complete.outputs.complete == 'true'", guard)
        self.assertNotIn("||", guard)

    def test_the_fill_job_does_not_save_after_a_cancel(self):
        [save] = [s for s in FILL_STEPS if s.get("id") == "save"]
        self.assertIn("!cancelled()", save["if"])
        self.assertNotIn("always()", save["if"])

    def test_the_fill_job_can_only_read(self):
        self.assertEqual(FILL["permissions"], {"contents": "read"})
        self.assertNotIn("permissions", FILL["jobs"]["fill"])

    # The unit tests resolve dependencies and Robolectric's jar that the device
    # tests don't.
    def test_both_jobs_run_the_native_unit_tests_before_saving(self):
        for steps in (ANDROID_STEPS, FILL_STEPS):
            runs = [str(s.get("run", "")) + str(s.get("with", {}).get("script", ""))
                    for s in steps]
            for package in ("oidc_android", "oidc_default_store"):
                self.assertTrue(
                    any(f":{package}:testDebugUnitTest" in run for run in runs),
                    package)

    @unittest.skipUnless(os.name == "posix", "runs the step's bash script")
    def test_one_test_case_makes_the_set_complete(self):
        script = self.save_steps()["[Deps] Is the dependency set complete?"]["run"]
        for cases, expected in ((0, ""), (1, "complete=true\n")):
            with tempfile.TemporaryDirectory() as directory:
                root = pathlib.Path(directory)
                results = root / "build/app/outputs/androidTest-results/connected"
                results.mkdir(parents=True)
                (results / "TEST-a.xml").write_text(
                    "<testsuite>" + "<testcase/>" * cases + "</testsuite>",
                    encoding="utf-8")
                output = root / "output"
                output.write_text("", encoding="utf-8")
                subprocess.run(
                    ["bash", "-c", script], cwd=root, check=True,
                    capture_output=True,
                    env={**os.environ, "HOME": directory,
                         "GITHUB_OUTPUT": str(output)})
                self.assertEqual(
                    output.read_text(encoding="utf-8"), expected, cases)


class NeverCancelled(unittest.TestCase):
    def test_a_newer_run_does_not_cancel_it(self):
        self.assertIs(FILL["concurrency"]["cancel-in-progress"], False)
        self.assertNotIn("concurrency", FILL["jobs"]["fill"])

    # A shared group would let another workflow's cancel-in-progress stop it.
    def test_its_concurrency_group_is_its_own(self):
        group = FILL["concurrency"]["group"]
        self.assertTrue(group.startswith("android-deps-cache-"), group)
        for path in (REPO / ".github/workflows").glob("*.y*ml"):
            if path.name != "android_deps_cache.yaml":
                self.assertNotIn("android-deps-cache-",
                                 path.read_text(encoding="utf-8"), path.name)

    def test_every_push_to_main_starts_it(self):
        # PyYAML reads the key `on` as True.
        on = FILL[True]
        self.assertEqual(on["push"], {"branches": ["main"]})
        self.assertIn("workflow_dispatch", on)
        self.assertNotIn("if", FILL["jobs"]["fill"])
        self.assertNotIn("needs", FILL["jobs"]["fill"])


if __name__ == "__main__":
    unittest.main()
