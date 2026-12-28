import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import check_web_same_tab_report as gate  # noqa: E402


def report(results=None, errors=()):
    """A report in which every case passed, except those given in [results]."""
    results = results or {}
    return {
        "errors": list(errors),
        "suites": [
            {
                "specs": [
                    {
                        "title": case,
                        "tests": [
                            {
                                "projectName": project,
                                "results": [
                                    {"status": status}
                                    for status in results.get(
                                        (project, case), ["passed"]
                                    )
                                ],
                            }
                        ],
                    }
                    for case in gate.CASES
                    for project in gate.PROJECTS
                ]
            }
        ],
    }


KEY = (gate.PROJECTS[0], gate.CASES[0])


class CheckWebSameTabReportTest(unittest.TestCase):
    def test_every_case_passed(self):
        self.assertEqual(gate.problems(report()), [])

    def test_anything_but_one_pass_fails(self):
        for statuses in (["failed"], ["skipped"], [], ["failed", "passed"]):
            with self.subTest(statuses=statuses):
                found = gate.problems(report({KEY: statuses}))
                self.assertEqual(len(found), 1, found)

    def test_a_missing_case_fails(self):
        short = report()
        del short["suites"][0]["specs"][0]
        self.assertEqual(len(gate.problems(short)), 1)

    def test_an_empty_report_fails(self):
        self.assertEqual(
            len(gate.problems({})), len(gate.PROJECTS) * len(gate.CASES)
        )

    def test_an_unlisted_case_fails(self):
        extra = report()
        extra["suites"][0]["specs"].append(
            {"title": "new", "tests": [{"projectName": "oidc", "results": []}]}
        )
        self.assertEqual(len(gate.problems(extra)), 1)

    def test_an_error_of_the_run_fails(self):
        found = gate.problems(report(errors=[{"message": "boom"}]))
        self.assertEqual(len(found), 1, found)


if __name__ == "__main__":
    unittest.main()
