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

    def test_no_files_is_a_failure(self):
        self.assertTrue(checker.check(REPO / "docs"))


if __name__ == "__main__":
    unittest.main()
