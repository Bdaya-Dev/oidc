"""Tests for tool/ci/check_lower_bounds.py.

Run: python3 -m unittest tool/ci/test_check_lower_bounds.py
"""

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_lower_bounds as clb  # noqa: E402


def package(version, **deps):
    return ("dir", {"name": "x", "version": version, "dependencies": deps})


PACKAGES = {
    "app": package("1.0.0", core="^1.0.0", http="^1.0.0"),
    "core": package("1.1.0", base="^2.0.0"),
    "base": package("2.0.0"),
}
ON_PUB = {"core": {"1.0.0"}, "base": {"2.0.0"}}


class LowerBoundsTest(unittest.TestCase):
    def local(self, workspace, packages=PACKAGES, on_pub=ON_PUB):
        return clb.local_dependencies("app", packages, workspace, on_pub.__getitem__)

    def test_local_takes_every_package_of_ours_from_the_copies(self):
        self.assertEqual(self.local("local"), {"core", "base"})

    def test_published_takes_what_pub_dev_has_from_pub_dev(self):
        self.assertEqual(self.local("published"), set())

    def test_published_takes_an_unpublished_bound_from_the_copies(self):
        packages = dict(PACKAGES, app=package("1.0.0", core="^1.1.0"))
        self.assertEqual(self.local("published", packages), {"core"})

    def test_a_bound_that_is_nowhere_fails(self):
        packages = dict(PACKAGES, app=package("1.0.0", core="^9.0.0"))
        with self.assertRaises(ValueError):
            self.local("published", packages)

    def test_lower_bound(self):
        for constraint, bound in [("^1.2.3", "1.2.3"), (">=0.13.0 <2.0.0", "0.13.0"),
                                  ("1.0.0", "1.0.0"), ("any", None)]:
            self.assertEqual(clb.lower_bound(constraint), bound, constraint)

    def test_standalone_drops_what_an_app_never_resolves(self):
        out = clb.standalone({"name": "x", "resolution": "workspace",
                              "dev_dependencies": {"test": "^1.0.0"}}, {"core": "/c"})
        self.assertEqual(out, {"name": "x", "dependency_overrides": {"core": {"path": "/c"}}})

    def test_only_direct_hosted_dependencies_are_pinned(self):
        spec = {"dependencies": {"http": "^1.0.0", "core": "^1.0.0",
                                 "flutter": {"sdk": "flutter"}}}
        self.assertEqual(clb.direct_bounds(spec, {"core"}), {"http": "1.0.0"})

    def test_every_bound_that_resolves_is_pinned(self):
        bounds = {"a": "1.0.0", "meta": "1.1.0", "z": "2.0.0"}
        self.assertEqual(clb.reachable(bounds, lambda pins: True), bounds)
        self.assertEqual(clb.reachable(bounds, lambda pins: "meta" not in pins),
                         {"a": "1.0.0", "z": "2.0.0"})

    def test_a_bound_that_lost_to_another_gets_its_own_set(self):
        bounds = {"a": "1.0.0", "b": "1.0.0", "meta": "1.0.0"}

        def resolves(pins):
            return "meta" not in pins and not {"a", "b"} <= set(pins)

        self.assertEqual(clb.pin_sets(bounds, resolves),
                         ([{"a": "1.0.0"}, {"b": "1.0.0"}], ["meta"]))
        self.assertEqual(clb.pin_sets(bounds, lambda pins: True), ([bounds], []))

    def test_public_libraries(self):
        with tempfile.TemporaryDirectory() as lib:
            for path, text in [("a.dart", ""), ("sub/b.dart", ""), ("src/c.dart", ""),
                               ("sub/d.g.dart", "part of 'b.dart';")]:
                os.makedirs(os.path.dirname(os.path.join(lib, path)), exist_ok=True)
                with open(os.path.join(lib, path), "w", encoding="utf-8") as f:
                    f.write(text)
            self.assertEqual(clb.public_libraries(lib), ["a.dart", "sub/b.dart"])

    def test_what_makes_it_run(self):
        for path, expected in [("packages/a/pubspec.yaml", True),
                               ("packages/a/lib/src/a.dart", True),
                               ("packages/a/bin/a.dart", True),
                               ("tool/ci/check_lower_bounds.py", True),
                               ("tool/ci/test_check_lower_bounds.py", True),
                               ("packages/a/test/a_test.dart", False),
                               ("packages/a/example/pubspec.yaml", False),
                               ("packages/ab/lib/a.dart", False)]:
            self.assertEqual(clb.affects([path], ["a"]), expected, path)

    def test_analyzer_errors(self):
        out = ('noise\n{"version":1,"diagnostics":[{"severity":"ERROR","problemMessage":"bad",'
               '"location":{"file":"a.dart","range":{"start":{"line":3}}}},'
               '{"severity":"INFO"}]}\n')
        self.assertEqual(clb.analyzer_errors(out), ["a.dart:3: bad"])


if __name__ == "__main__":
    unittest.main()
