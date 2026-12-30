"""Tests for check_workflow_caches.py."""

import pathlib
import re
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import check_workflow_caches as checker

REPO = pathlib.Path(__file__).resolve().parents[2]
MAIN = "github.event_name == 'push' && github.ref == 'refs/heads/main'"


def problems(*steps):
    return checker.check_steps("w.yaml:job", list(steps))


class Rules(unittest.TestCase):
    def test_restore_is_accepted(self):
        self.assertEqual(problems({"uses": "actions/cache/restore@v6"}), [])

    def test_combined_cache_saves_on_pull_requests(self):
        self.assertTrue(problems({"uses": "actions/cache@v6"}))

    def test_save_gated_on_main_is_accepted(self):
        step = {"uses": "actions/cache/save@v6", "if": "x != 'y' && " + MAIN}
        self.assertEqual(problems(step), [])

    def test_save_without_a_main_gate_fails(self):
        self.assertTrue(problems({"uses": "actions/cache/save@v6"}))
        self.assertTrue(problems({"uses": "actions/cache/save@v6", "if": "always()"}))

    def test_save_with_an_or_beside_the_gate_fails(self):
        step = {"uses": "actions/cache/save@v6", "if": "always() || " + MAIN}
        self.assertTrue(problems(step))

    def test_setup_gradle_needs_read_only_off_main(self):
        uses = "gradle/actions/setup-gradle@v6"
        self.assertTrue(problems({"uses": uses}))
        self.assertEqual(problems({"uses": uses, "with": {
            "cache-read-only": "${{ github.ref_name != github.event.repository.default_branch }}",
        }}), [])
        # A job that never writes is read-only off the default branch too.
        self.assertEqual(problems({"uses": uses, "with": {"cache-read-only": True}}), [])
        self.assertTrue(problems({"uses": uses, "with": {"cache-read-only": False}}))

    def test_gradle_before_the_ci_init_script_fails(self):
        build = {"run": "flutter build apk --config-only"}
        install = {"run": 'cp "$GITHUB_WORKSPACE/tool/ci/gradle/ci-repositories.init.gradle" ~/.gradle/init.d/'}
        self.assertTrue(problems(build))
        self.assertTrue(problems(build, install))
        self.assertTrue(problems({"run": "./gradlew test"}))
        self.assertEqual(problems(install, build), [])

    # A job with a working-directory would look for the file under it.
    def test_the_init_script_copied_by_a_relative_path_fails(self):
        self.assertTrue(problems(
            {"run": "cp tool/ci/gradle/ci-repositories.init.gradle ~/.gradle/init.d/"}))


    # android-emulator-runner exports ANDROID_AVD_HOME=$HOME/.android/avd,
    # whatever the job set before.
    def test_an_avd_cache_outside_the_home_directory_fails(self):
        step = {"uses": "actions/cache/restore@v6",
                "with": {"key": "avd-v1-image${{ x }}", "path": "/mnt/.android/avd/*\n/mnt/.android/adb*"}}
        self.assertTrue(problems(step))
        step["with"]["path"] = "~/.android/avd/*\n~/.android/adb*"
        self.assertEqual(problems(step), [])

    def test_an_avd_save_without_a_check_of_the_snapshot_fails(self):
        save = {"uses": "actions/cache/save@v6", "if": MAIN,
                "with": {"key": "avd-v1-image${{ x }}", "path": "~/.android/avd/*"}}
        check = {"run": 'test -d "$HOME/.android/avd/test.avd/snapshots/default_boot"'}
        self.assertTrue(problems(save))
        self.assertTrue(problems(save, check))
        self.assertEqual(problems(check, save), [])


    def test_a_flutter_sdk_cache_off_macos_fails(self):
        step = {"uses": "actions/cache/restore@v6",
                "with": {"path": "${{ env.FLUTTER_SDK_CACHE_PATH }}"}}
        self.assertTrue(problems(step))
        step["if"] = "runner.os != 'Linux'"
        self.assertTrue(problems(step))
        step["if"] = "runner.environment != 'self-hosted' && runner.os == 'macOS'"
        self.assertEqual(problems(step), [])

    # A snapshot nothing saves costs a boot, and the emulator can hang when it
    # is stopped to write one.
    def test_an_avd_snapshot_generated_off_main_fails(self):
        create = {"uses": "reactivecircus/android-emulator-runner@v2",
                  "with": {"force-avd-creation": True},
                  "if": "steps.avd-cache.outputs.cache-hit != 'true'"}
        self.assertTrue(problems(create))
        create["if"] = MAIN + " && " + create["if"]
        self.assertEqual(problems(create), [])


    # melos-action is continue-on-error, so a failed bootstrap reaches the
    # save, and the partial cache would be restored under the exact key.
    def test_a_save_after_a_tolerated_bootstrap_needs_its_outcome(self):
        boot = {"uses": "bluefireteam/melos-action@main", "id": "bootstrap",
                "continue-on-error": True, "with": {"run-bootstrap": True}}
        save = {"uses": "actions/cache/save@v6", "if": MAIN}
        self.assertTrue(problems(boot, save))
        save["if"] = MAIN + " && steps.bootstrap.outcome == 'success'"
        self.assertEqual(problems(boot, save), [])

    def test_setup_gradle_without_a_cache_is_accepted(self):
        self.assertEqual(problems({"uses": "gradle/actions/setup-gradle@v6",
                                   "with": {"cache-disabled": True}}), [])

    def test_an_avd_key_needs_a_version_and_the_image_revision(self):
        step = {"uses": "actions/cache/restore@v6", "with": {
            "key": "avd-33-x86_64", "path": "~/.android/avd/*"}}
        self.assertTrue(problems(step))
        step["with"]["key"] = "avd-v1-image${{ steps.image.outputs.revision }}-33"
        self.assertEqual(problems(step), [])


class Order(unittest.TestCase):
    # A snapshot saved after the tests would carry the app and its data into
    # every later run.
    SAVE = f"""\
      - uses: actions/cache/save@v6
        if: {MAIN}
        with:
          key: ${{{{ steps.avd.outputs.cache-primary-key }}}}
          path: ~/.android/avd/*
"""
    CHECK = """\
      - run: test -d "$HOME/.android/avd/test.avd/snapshots/default_boot"
"""
    CREATE = f"""\
      - uses: reactivecircus/android-emulator-runner@v2
        if: {MAIN}
        with:
          force-avd-creation: true
          script: echo created
"""

    def check(self, *steps):
        with tempfile.TemporaryDirectory() as root:
            workflows = pathlib.Path(root) / ".github/workflows"
            workflows.mkdir(parents=True)
            (workflows / "w.yaml").write_text(
                "jobs:\n  android:\n    steps:\n" + "".join(steps), encoding="utf-8")
            return checker.check(root)

    def test_a_save_before_the_tests_is_accepted(self):
        tests = "      - uses: reactivecircus/android-emulator-runner@v2\n"
        self.assertEqual(self.check(self.CREATE, self.CHECK, self.SAVE, tests), [])

    def test_a_save_after_a_step_that_uses_the_emulator_fails(self):
        for tests in [
            "      - uses: reactivecircus/android-emulator-runner@v2\n",
            "      - run: patrol_plus test --no-uninstall\n",
            "      - run: patrol test\n",
            "      - run: ./gradlew :app:connectedDebugAndroidTest\n",
        ]:
            with self.subTest(tests):
                problems = self.check(self.CHECK, tests, self.SAVE)
                self.assertTrue(any("before the tests" in p for p in problems), problems)


    RUNNER = "      - uses: reactivecircus/android-emulator-runner@v2\n"

    def creating(self, script):
        return (f"      - uses: reactivecircus/android-emulator-runner@v2\n"
                f"        if: {MAIN}\n        with:\n          force-avd-creation: true\n"
                f"          script: |\n            {script}\n")

    def assertTooLate(self, *steps):
        problems = self.check(*steps)
        self.assertTrue(any("before the tests" in p for p in problems), problems)

    def test_the_snapshot_step_may_only_run_no_op_commands(self):
        for script in ["true", ":", "echo 'a; b'  # patrol test", "# patrol test\n            echo ok"]:
            with self.subTest(script):
                self.assertEqual(self.check(self.creating(script), self.CHECK, self.SAVE), [])
        for script in [
            "./android_emulator_ci.sh",
            "flutter test integration_test",
            "flutter drive --target=x",
            "./gradlew :app:connectedCheck",
            "echo ok && ./run.sh",
            "echo $(./run.sh)",
            "echo ok\n            ./run.sh",
        ]:
            with self.subTest(script):
                self.assertTooLate(self.CHECK, self.creating(script), self.SAVE)

    def test_other_forms_of_running_tests_count(self):
        for run in [
            "patrol --verbose test",
            "patrol_plus --verbose --no-interactive test",
            "./gradlew connectedCheck",
            "patrol_plus \\\n          test",
        ]:
            with self.subTest(run):
                step = f"      - run: |\n          {run}\n"
                self.assertTooLate(self.CHECK, step, self.SAVE)

    def test_a_comment_does_not_count(self):
        step = "      - run: |\n          # patrol test runs later\n          true\n"
        self.assertEqual(self.check(self.CHECK, step, self.SAVE), [])

    def test_the_jvm_unit_tests_do_not_count(self):
        step = "      - run: ./gradlew :oidc_android:testDebugUnitTest\n"
        # Other rules flag this fixture's missing init script; only order counts.
        problems = self.check(self.CHECK, step, self.SAVE)
        self.assertFalse(any("before the tests" in p for p in problems), problems)

    def test_installing_or_testing_the_app_counts_in_any_step(self):
        for run in [
            "adb install app-debug.apk",
            'adb -s "$EMU_ID" install -r app-debug.apk',
            "flutter test integration_test",
            "flutter test --coverage integration_test/app_test.dart",
            "flutter drive --target=test_driver/app.dart",
        ]:
            with self.subTest(run):
                self.assertTooLate(self.CHECK, f"      - run: |\n          {run}\n", self.SAVE)

    def test_flutter_unit_tests_do_not_count(self):
        step = "      - run: flutter test --coverage\n"
        self.assertEqual(self.check(self.CHECK, step, self.SAVE), [])

    def test_only_an_android_directory_is_an_android_path(self):
        other = self.SAVE.replace("~/.android/avd/*", "~/.m2/repository/com/x.android")
        other = other.replace("steps.avd.outputs", "steps.m2.outputs")
        self.assertEqual(self.check(self.RUNNER, other), [])

    def composite(self, name, steps, caller):
        with tempfile.TemporaryDirectory() as root:
            root = pathlib.Path(root)
            (root / ".github/workflows").mkdir(parents=True)
            (root / f".github/actions/{name}").mkdir(parents=True)
            (root / f".github/actions/{name}/action.yaml").write_text(
                "runs:\n  using: composite\n  steps:\n" + steps, encoding="utf-8")
            (root / ".github/workflows/w.yaml").write_text(
                "jobs:\n  android:\n    steps:\n" + caller, encoding="utf-8")
            return checker.check(root)

    def test_local_actions_are_followed(self):
        call = "      - uses: ./.github/actions/a\n"
        for steps, caller in [("      - run: patrol test\n", call + self.SAVE),
                              (self.SAVE, self.RUNNER + call)]:
            with self.subTest(caller):
                problems = self.composite("a", steps, self.CHECK + caller)
                self.assertTrue(any("w.yaml" in p and "before the tests" in p
                                    for p in problems), problems)

    def test_a_local_action_that_is_not_there_fails(self):
        problems = self.check("      - uses: ./.github/actions/missing\n")
        self.assertTrue(any("missing" in p for p in problems), problems)


class Repository(unittest.TestCase):
    def test_every_workflow_and_action_obeys_the_rules(self):
        self.assertEqual(checker.check(REPO), [])

    # Whichever job saves the pub cache, it holds every tool a job activates.
    def test_the_saved_pub_cache_holds_the_tools_tests_yaml_activates(self):
        activation = re.compile(r"pub global activate ([a-z_]+(?: [0-9][0-9.]*)?)")
        used = activation.findall((REPO / ".github/workflows/tests.yaml").read_text(encoding="utf-8"))
        action = (REPO / ".github/actions/flutter_base/action.yaml").read_text(encoding="utf-8")
        before_save = action.split("name: Save pub dependencies")[0]
        self.assertTrue(used)
        self.assertEqual(set(used) - set(activation.findall(before_save)), set())

    # A tested push to main runs no job, so the nightly has to save the pub
    # cache as well.
    def test_the_pub_cache_is_saved_by_any_run_on_main(self):
        action = (REPO / ".github/actions/flutter_base/action.yaml").read_text(encoding="utf-8")
        save = action.split("name: Activate the tools the pub cache should hold")[1]
        self.assertNotIn("github.event_name", save)

    def test_no_files_is_a_failure(self):
        self.assertTrue(checker.check(REPO / "docs"))


if __name__ == "__main__":
    unittest.main()
