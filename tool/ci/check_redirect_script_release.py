#!/usr/bin/env python3
"""Fails a release of `oidc_web` that accepts an `oidc_web_core` without the
redirect page's script.

`oidc_web` declares that file as an asset, so an app which resolves such an
`oidc_web_core` can't run `flutter test` or build for the web. `melos version`
raises the constraint itself; a release prepared by hand may not.

Run from the repository root, with the release tags fetched.
"""

import re
import subprocess
import sys

CORE, WEB, FILE = "oidc_web_core", "oidc_web", "lib/redirect.js"


def _field(package, pattern):
    path = f"packages/{package}/pubspec.yaml"
    with open(path, encoding="utf-8") as pubspec:
        found = re.search(pattern, pubspec.read(), re.M)
    if not found:
        sys.exit(f"::error::{path}: no line matches {pattern}")
    return found[1]


def _git_ok(*args):
    return subprocess.run(["git", *args], capture_output=True).returncode == 0


def _tagged(package, version):
    tag = f"refs/tags/{package}-v{version}"
    return _git_ok("rev-parse", "-q", "--verify", tag)


def main():
    version = r"^version: (\S+)"
    if _tagged(WEB, _field(WEB, version)):
        return 0  # No release of oidc_web is pending.
    lowest = _field(WEB, rf"^  {CORE}: \^?(\d\S*)$")
    if _tagged(CORE, lowest):
        path = f"{CORE}-v{lowest}:packages/{CORE}/{FILE}"
        ok = _git_ok("cat-file", "-e", path)
    else:
        # Released together with oidc_web, from this checkout.
        ok = lowest == _field(CORE, version) and _git_ok(
            "cat-file", "-e", f"HEAD:packages/{CORE}/{FILE}"
        )
    if not ok:
        print(f"::error::{WEB} accepts {CORE} {lowest}, which has no {FILE}.")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
