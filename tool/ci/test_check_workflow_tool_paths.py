"""Self-test for check_workflow_tool_paths.py.

Run: python3 -m unittest tool/ci/test_check_workflow_tool_paths.py
"""

import os
import subprocess
import sys
import tempfile
import textwrap
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "check_workflow_tool_paths.py")
REPO = os.path.dirname(os.path.dirname(HERE))


def check(*paths):
    return subprocess.run(
        [sys.executable, "-I", SCRIPT, *paths], capture_output=True, text=True
    )


class CheckWorkflowToolPathsTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)

    def workflow(self, text):
        p = os.path.join(self.tmp.name, "wf.yaml")
        with open(p, "w", newline="\n") as f:
            f.write(textwrap.dedent(text))
        return p

    def test_relative_path_under_job_default_dir_is_flagged(self):
        p = self.workflow(
            """
            on: push
            jobs:
              a:
                runs-on: ubuntu-latest
                defaults:
                  run:
                    working-directory: packages/x
                steps:
                  - run: ./tool/ci/stop.sh
            """
        )
        r = check(p)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("::error", r.stdout)
        self.assertIn("tool/ci/stop.sh", r.stdout)

    def test_workspace_path_is_not_flagged(self):
        p = self.workflow(
            """
            on: push
            jobs:
              a:
                runs-on: ubuntu-latest
                defaults:
                  run:
                    working-directory: packages/x
                steps:
                  - run: |
                      "$GITHUB_WORKSPACE/tool/ci/stop.sh"
                      python3 "${GITHUB_WORKSPACE}/tool/ci/y.py"
            """
        )
        r = check(p)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_relative_path_at_repo_root_is_fine(self):
        p = self.workflow(
            """
            on: push
            jobs:
              a:
                runs-on: ubuntu-latest
                steps:
                  - run: python3 -m unittest tool/ci/test_a.py
                  - run: bash tool/ci/run.sh
            """
        )
        self.assertEqual(check(p).returncode, 0)

    def test_step_working_directory_overrides_job_default(self):
        p = self.workflow(
            """
            on: push
            jobs:
              a:
                runs-on: ubuntu-latest
                defaults:
                  run:
                    working-directory: packages/x
                steps:
                  - run: ./tool/ci/ok.sh
                    working-directory: .
                  - run: ./tool/ci/bad.sh
                    working-directory: packages/y
            """
        )
        r = check(p)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("bad.sh", r.stdout)
        self.assertNotIn("ok.sh", r.stdout)

    def test_workflow_default_dir_applies_and_job_default_overrides_it(self):
        p = self.workflow(
            """
            on: push
            defaults:
              run:
                working-directory: packages/x
            jobs:
              a:
                runs-on: ubuntu-latest
                steps:
                  - run: tool/ci/from_workflow_default.sh
              b:
                runs-on: ubuntu-latest
                defaults:
                  run:
                    working-directory: .
                steps:
                  - run: tool/ci/job_back_at_root.sh
            """
        )
        r = check(p)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("from_workflow_default.sh", r.stdout)
        self.assertNotIn("job_back_at_root.sh", r.stdout)

    def test_expression_working_directory_is_treated_as_not_root(self):
        p = self.workflow(
            """
            on: push
            jobs:
              a:
                runs-on: ubuntu-latest
                steps:
                  - run: ./tool/ci/x.sh
                    working-directory: ${{ matrix.dir }}
            """
        )
        self.assertEqual(check(p).returncode, 1)

    def test_comment_lines_and_uses_steps_are_ignored(self):
        p = self.workflow(
            """
            on: push
            jobs:
              a:
                runs-on: ubuntu-latest
                defaults:
                  run:
                    working-directory: packages/x
                steps:
                  - uses: actions/checkout@v4
                  - run: |
                      # see tool/ci/stop.sh
                      echo ok
            """
        )
        self.assertEqual(check(p).returncode, 0)

    def test_unparseable_workflow_fails_closed(self):
        p = self.workflow("jobs: [unclosed\n")
        self.assertEqual(check(p).returncode, 2)

    def test_repo_workflows_pass(self):
        # The real workflows: this is the check that would have caught
        # `run: ./tool/ci/stop_logcat_stream.sh` in a packages/oidc/example job.
        r = subprocess.run(
            [sys.executable, "-I", SCRIPT],
            capture_output=True,
            text=True,
            cwd=REPO,
        )
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()
