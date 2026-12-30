"""Tests for tool/ci/job_select.py, the E2E job selection behind tests.yaml's
`changes` job, and tool/ci/coverage_flags.py.

Run: python3 -m unittest tool/ci/test_job_select.py
Needs git with this repository's full history (the replayed pull requests
read old commits), yq on PATH, and Python 3.9+.

The fixture is two lists of cases that each name a base and a head commit and
the exact set of E2E groups the selection must answer:
  - REPLAYED: the 40 pull requests in tool/ci/job_select_fixture.json, each
    one merge^1..merge on main;
  - ADVERSARIAL: commits built on top of HEAD with git plumbing, in a
    temporary object directory that borrows this repository's objects, so
    nothing is written to the repository itself.
tool/ci/mutation_check_job_select.py runs the same fixture against broken
copies of job_select.py.
"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
sys.path.insert(0, HERE)

import job_select  # noqa: E402

FIXTURE = os.path.join(HERE, "job_select_fixture.json")
ALL = sorted(job_select.GROUPS)


class Fallback(list):
    """A case's expected groups when the selection must give up: every group,
    with `unclear` set. A plain list means it must answer by its rules."""


FALLBACK = Fallback(ALL)
GUARD = "packages/oidc/example/integration_test/conformance/macos_browser_guard.dart"
PATROL_APP = "packages/oidc/example/patrol_test/app_test.dart"
MANAGER = "packages/oidc/example/integration_test/conformance/manager.dart"
SHARED = "packages/oidc/example/integration_test/shared_e2e.dart"


def git(*args, env=None, stdin=None):
    return subprocess.run(["git", "-c", "core.protectNTFS=false", *args], cwd=ROOT, env=env,
                          input=stdin, capture_output=True, check=True).stdout


class Scratch:
    """Commits on top of real ones, written to a temporary object directory.
    `env` makes git (and job_select.Repo) see both object stores."""

    def __init__(self):
        self.tmp = tempfile.TemporaryDirectory()
        real = git("rev-parse", "--path-format=absolute", "--git-common-dir").decode().strip()
        objects = os.path.join(self.tmp.name, "objects")
        os.makedirs(objects)
        self.env = dict(os.environ, GIT_OBJECT_DIRECTORY=objects,
                        GIT_ALTERNATE_OBJECT_DIRECTORIES=os.path.join(real, "objects"))
        self.n = 0

    def read(self, rev, path):
        return git("cat-file", "blob", f"{rev}:{path}", env=self.env).decode("utf-8")

    def commit(self, parent, changes):
        """`changes`: {path: new text, or None to delete}."""
        self.n += 1
        env = dict(self.env, GIT_INDEX_FILE=os.path.join(self.tmp.name, f"index{self.n}"))
        git("read-tree", parent, env=env)
        info = b""
        for path, text in changes.items():
            if text is None:
                info += b"0 " + b"0" * 40 + b"\t" + path.encode() + b"\0"
            else:
                sha = git("hash-object", "-w", "--stdin", env=env, stdin=text.encode()).strip()
                info += b"100644 " + sha + b"\t" + path.encode() + b"\0"
        git("update-index", "-z", "--index-info", env=env, stdin=info)
        tree = git("write-tree", env=env).strip().decode()
        return git("-c", "user.name=t", "-c", "user.email=t@t", "commit-tree", tree,
                   "-p", parent, "-m", f"case {self.n}", env=env).strip().decode()

    def cleanup(self):
        self.tmp.cleanup()


def edit(scratch, rev, path, extra="\n// changed\n"):
    return scratch.read(rev, path) + extra


def first(scratch, rev, prefix, suffix=".dart"):
    """The first tracked file under `prefix`, so cases follow the tree."""
    out = git("ls-tree", "-r", "-z", "--name-only", rev, "--", prefix, env=scratch.env)
    names = sorted(n.decode() for n in out.split(b"\0") if n and n.decode().endswith(suffix))
    assert names, prefix
    return names[0]


def adversarial_cases(scratch):
    """[(id, base, head, expected groups, policy or None)], built on HEAD."""
    head = git("rev-parse", "HEAD").decode().strip()
    s = scratch
    cases = []

    def case(cid, changes, expected, base=head, policy=None):
        cases.append((cid, base, s.commit(base, changes), sorted(expected), policy))

    android_lib = first(s, head, "packages/oidc_android/lib/")
    web_lib = first(s, head, "packages/oidc_web/lib/")
    web_core_lib = first(s, head, "packages/oidc_web_core/lib/")
    darwin_lib = first(s, head, "packages/oidc_darwin/lib/")
    core_lib = first(s, head, "packages/oidc_core/lib/src/")
    desktop_lib = first(s, head, "packages/oidc_desktop/lib/")
    listener_lib = first(s, head, "packages/oidc_loopback_listener/lib/")
    linux_lib = first(s, head, "packages/oidc_linux/lib/")
    windows_lib = first(s, head, "packages/oidc_windows/lib/")
    jose_lib = first(s, head, "packages/jose_plus/lib/")
    cli_lib = first(s, head, "packages/oidc_cli/lib/")
    swift = first(s, head, "packages/oidc_darwin/darwin/oidc_darwin/Sources/", ".swift")
    coord_test = first(s, head, "packages/oidc_darwin/darwin/coordinator_tests/Tests/", ".swift")
    kotlin = first(s, head, "packages/oidc_android/android/src/main/", ".kt")

    # A new package directory, inside and outside the workspace.
    case("new package outside the workspace", {"packages/oidc_new/lib/a.dart": "int a = 1;\n"}, ALL)
    case("new workspace member", {
        "packages/oidc_new/lib/a.dart": "int a = 1;\n",
        "packages/oidc_new/pubspec.yaml": "name: oidc_new\nresolution: workspace\n",
        "pubspec.yaml": s.read(head, "pubspec.yaml").replace(
            "workspace:\n", "workspace:\n  - packages/oidc_new\n", 1)}, ALL)
    # Renames: --no-renames lists the old path too.
    case("rename out of a mapped lib into test", {
        core_lib: None, "packages/oidc_core/test/moved.dart": s.read(head, core_lib)}, ALL)
    case("rename from oidc_android lib into its test", {
        android_lib: None, "packages/oidc_android/test/moved.dart": s.read(head, android_lib)}, ["android"])
    # oidc_web_core selects every group: oidc_default_store, which every
    # platform builds, lists it as a dependency.
    case("rename from oidc_web_core test into its lib", {
        "packages/oidc_web_core/lib/src/moved.dart": "int moved = 1;\n"}, ALL)
    # Names git quotes without -z, non-ASCII names, a newline in a name.
    case("quoted and tab names under oidc_android", {
        'packages/oidc_android/lib/src/a "q".dart': "int q = 1;\n",
        "packages/oidc_android/lib/src/tab\there.dart": "int t = 1;\n",
        "packages/oidc_android/lib/src/back\\slash.dart": "int b = 1;\n"}, ["android"])
    case("non-ASCII name under oidc_web", {"packages/oidc_web/lib/src/\u00fc\u00f1\u00ee.dart": "int u = 1;\n"},
         ["web"])
    case("newline in a name is one path", {
        "packages/oidc_cli/lib/x\npackages/oidc_core/lib/y.dart": "int x = 1;\n"}, [])
    # Deleted files.
    case("deleted oidc_web lib file", {web_lib: None}, ["web"])
    case("deleted Swift source", {swift: None}, ["apple"])
    # Leaf pubspecs and lockfiles.
    case("oidc_cli pubspec", {"packages/oidc_cli/pubspec.yaml":
                              edit(s, head, "packages/oidc_cli/pubspec.yaml", "\n# x\n")}, ALL)
    case("an example member's pubspec", {"packages/oidc_android/example/pubspec.yaml":
                                         edit(s, head, "packages/oidc_android/example/pubspec.yaml", "\n# x\n")}, ALL)
    case("a lockfile under tool/", {"tool/ci/dart_tokens/pubspec.lock":
                                    edit(s, head, "tool/ci/dart_tokens/pubspec.lock", "\n# x\n")}, ALL)
    case("a new pubspec_overrides.yaml", {"packages/oidc_core/pubspec_overrides.yaml": "{}\n"}, ALL)
    # Where every other rule would answer none.
    case("pubspec_overrides.yaml in a member no E2E job builds",
         {"packages/oidc_cli/pubspec_overrides.yaml": "{}\n"}, ALL)
    case("a lockfile under a member's test/", {"packages/oidc_core/test/fixture/pubspec.lock": "x\n"}, ALL)
    # Package map: federated pruning and the harness split.
    case("oidc_darwin lib", {darwin_lib: edit(s, head, darwin_lib)}, ["apple"])
    case("oidc_loopback_listener lib", {listener_lib: edit(s, head, listener_lib)},
         ["apple", "linux", "windows"])
    case("oidc_desktop lib", {desktop_lib: edit(s, head, desktop_lib)}, ["linux", "windows"])
    case("oidc_linux lib", {linux_lib: edit(s, head, linux_lib)}, ["linux"])
    case("oidc_windows lib", {windows_lib: edit(s, head, windows_lib)}, ["windows"])
    case("oidc_android lib", {android_lib: edit(s, head, android_lib)}, ["android"])
    case("oidc_web_core lib", {web_core_lib: edit(s, head, web_core_lib)}, ALL)
    case("oidc_android and oidc_web lib", {android_lib: edit(s, head, android_lib),
                                           web_lib: edit(s, head, web_lib)}, ["android", "web"])
    case("oidc_core lib", {core_lib: edit(s, head, core_lib)}, ALL)
    case("jose_plus lib", {jose_lib: edit(s, head, jose_lib)}, ALL)
    case("oidc_cli lib", {cli_lib: edit(s, head, cli_lib)}, [])
    case("an example member's lib", {"packages/oidc_android/example/lib/main.dart":
                                     edit(s, head, "packages/oidc_android/example/lib/main.dart")}, [])
    # The harness importing an implementation directly undoes the pruning.
    imp = "import 'package:oidc_darwin/oidc_darwin.dart';\n"
    reimport = s.commit(head, {PATROL_APP: imp + s.read(head, PATROL_APP)})
    case("oidc_darwin lib while patrol_test imports it", {darwin_lib: edit(s, reimport, darwin_lib)},
         ALL, base=reimport)
    cond = "import 'browser.dart' if (dart.library.io) 'package:oidc_darwin/oidc_darwin.dart';\n"
    conditional = s.commit(head, {MANAGER: cond + s.read(head, MANAGER)})
    case("oidc_darwin lib behind a conditional import in the shared harness",
         {darwin_lib: edit(s, conditional, darwin_lib)}, ALL, base=conditional)
    mac_android = s.commit(head, {GUARD: "import 'package:oidc_android/oidc_android.dart';\n"
                                  + s.read(head, GUARD)})
    case("oidc_android lib while the macOS-only guard imports it",
         {android_lib: edit(s, mac_android, android_lib)}, ["android", "apple"], base=mac_android)
    oidc_web_import = s.commit(head, {"packages/oidc/lib/src/zz_web.dart":
                                      "export 'package:oidc_web/oidc_web.dart';\n"})
    case("oidc_web lib while the oidc package imports it", {web_lib: edit(s, oidc_web_import, web_lib)},
         ALL, base=oidc_web_import)
    # Unit tests run on Ubuntu, except the ones that need Windows.
    case("a member's Windows tests",
         {"packages/oidc_default_store/testing/windows/zz_test.dart": "void main() {}\n"}, ["windows"])
    # The example: unit tests, harness, platform runners.
    case("example unit test", {"packages/oidc/example/test/zz_test.dart": "void main() {}\n"}, [])
    case("example integration_test file", {"packages/oidc/example/integration_test/zz.dart":
                                           "int z = 1;\n"}, ALL)
    case("example patrol_test file", {"packages/oidc/example/patrol_test/zz.dart": "int z = 1;\n"}, ALL)
    case("example ios runner", {"packages/oidc/example/ios/zz.txt": "x\n"}, ["apple"])
    case("example macos runner", {"packages/oidc/example/macos/zz.txt": "x\n"}, ["apple"])
    case("example android runner", {"packages/oidc/example/android/zz.txt": "x\n"}, ["android"])
    case("example web runner", {"packages/oidc/example/web/zz.txt": "x\n"}, ["web"])
    case("example linux runner", {"packages/oidc/example/linux/zz.txt": "x\n"}, ["linux"])
    case("example windows runner", {"packages/oidc/example/windows/zz.txt": "x\n"}, ["windows"])
    case("example lib", {"packages/oidc/example/lib/zz.dart": "int z = 1;\n"}, ALL)
    helper = "packages/oidc/example/test/zz_support.dart"
    uses_test = s.commit(head, {helper: "int z = 1;\n",
                                SHARED: "import '../test/zz_support.dart';\n" + s.read(head, SHARED)})
    case("an example test file the harness imports", {helper: "int z = 2;\n"}, ALL, base=uses_test)
    cond_rel = s.commit(head, {helper: "int z = 1;\n", MANAGER: "import 'browser.dart' if (dart.library.io) "
                               "'../../test/zz_support.dart';\n" + s.read(head, MANAGER)})
    case("an example test file only a conditional import reaches", {helper: "int z = 2;\n"}, ALL,
         base=cond_rel)
    # A member reached only through the example's dev_dependencies.
    dev_only = s.commit(head, {
        "packages/oidc_zz/pubspec.yaml": "name: oidc_zz\nresolution: workspace\n",
        "packages/oidc_zz/lib/zz.dart": "int z = 1;\n",
        "pubspec.yaml": s.read(head, "pubspec.yaml").replace("workspace:\n", "workspace:\n  - packages/oidc_zz\n", 1),
        "packages/oidc/example/pubspec.yaml": s.read(head, "packages/oidc/example/pubspec.yaml").replace(
            "dev_dependencies:\n", "dev_dependencies:\n  oidc_zz: any\n", 1)})
    case("lib of a member only the example's dev_dependencies name", {"packages/oidc_zz/lib/zz.dart": "int z = 2;\n"},
         ALL, base=dev_only)
    # Native sources and other member files.
    case("oidc_android Kotlin", {kotlin: edit(s, head, kotlin)}, ["android"])
    case("an android/ directory in a member every platform builds",
         {"packages/oidc_core/android/zz.kt": "class Z\n"}, ["android"])
    case("darwin-coordinator test", {coord_test: edit(s, head, coord_test)}, ["apple"])
    case("oidc_core analysis_options", {"packages/oidc_core/analysis_options.yaml":
                                        edit(s, head, "packages/oidc_core/analysis_options.yaml", "\n# x\n")}, [])
    case("unrecognised file in a member", {"packages/oidc_core/zz.cfg": "x\n"}, ALL)
    case("member Markdown", {"packages/oidc_android/CHANGELOG.md": "x\n"}, [])
    # tests.yaml, compared job by job.
    wf = s.read(head, job_select.WORKFLOW)

    def wf_case(cid, old, new, expected):
        assert wf.count(old) == 1, (cid, old)
        case(cid, {job_select.WORKFLOW: wf.replace(old, new)}, expected)

    wf_case("tests.yaml top-level env", "  TEST_PRESET: all\n", "  TEST_PRESET: some\n", ALL)
    wf_case("tests.yaml concurrency", "  cancel-in-progress: true\n", "  cancel-in-progress: false\n", ALL)
    wf_case("tests.yaml trigger", "  merge_group:\n", "  merge_group:\n    types: [checks_requested]\n", ALL)
    wf_case("tests.yaml changes job", "  changes:\n    runs-on: ubuntu-latest\n    timeout-minutes: 10\n",
            "  changes:\n    runs-on: ubuntu-latest\n    timeout-minutes: 11\n", ALL)
    wf_case("tests.yaml ci-gate job", "  ci-gate:\n    if: always()\n",
            "  ci-gate:\n    if: always()\n    continue-on-error: false\n", ALL)
    # Even a policy that lists them as unit jobs cannot make an edit to the
    # selection itself select less.
    bad = job_select.load_policy()
    bad = dict(bad, no_group=list(bad["no_group"]) + list(job_select.SELECTION_JOBS))
    old = "  changes:\n    runs-on: ubuntu-latest\n    timeout-minutes: 10\n"
    case("tests.yaml changes job, with a policy calling it a unit job",
         {job_select.WORKFLOW: wf.replace(old, old.replace("10", "11"))}, ALL, policy=bad)
    wf_case("tests.yaml android job", "    if: ${{ needs.changes.outputs.android == 'true' }}\n",
            "    if: ${{ needs.changes.outputs.android == 'true' }}\n    continue-on-error: false\n",
            ["android"])
    wf_case("tests.yaml darwin-coordinator job", "    container: swift:6.0\n", "    container: swift:6.1\n",
            ["apple"])
    wf_case("tests.yaml unit_core job", "    timeout-minutes: 35\n", "    timeout-minutes: 36\n", [])
    wf_case("tests.yaml comment only", "# Heavily inspired by", "# Inspired by", [])
    wf_case("tests.yaml new job", "jobs:\n", "jobs:\n  zz:\n    runs-on: ubuntu-latest\n"
            "    steps:\n      - run: echo\n", ALL)
    # Helpers, by what references them.
    for cid, path, expected in [
        ("plist_has_keys.py, used by macos_integration.yaml", "tool/ci/plist_has_keys.py", ["apple"]),
        ("sdk_package_revision.py, used by android", "tool/ci/sdk_package_revision.py", ["android"]),
        ("ios_ci_metrics.py, used by ios", ".github/scripts/ios_ci_metrics.py", ["apple"]),
        ("scrub_artifacts.py, used by a composite action", "tool/ci/scrub_artifacts.py", ALL),
        ("a unit-only helper test", "tool/ci/test_scrub_artifacts.py", []),
        ("job_select.py itself", "tool/ci/job_select.py", ALL),
        ("a helper of the token comparison", "tool/ci/dart_tokens/lib/same_tokens.dart", ALL),
        ("a composite action", ".github/actions/integration_test_base/action.yaml", ALL),
        ("the reusable macOS workflow", ".github/workflows/macos_integration.yaml", ["apple"]),
        ("a workflow tests.yaml does not use", ".github/workflows/docs.yaml", []),
        ("a script only another workflow uses", ".github/scripts/firebase_channel_deploy.sh", []),
        # Also called by the release backfill script, which nothing in CI
        # references (a maintainer runs it by hand): unknown, so everything.
        # (Do not name that script in this file: the lookup reads it too.)
        ("a release tool a hand-run script also calls", "tool/create_github_release.sh", ALL),
    ]:
        case(cid, {path: edit(s, head, path, "\n# changed\n")}, expected)
    # Built from parts so this file, which the lookup also reads, never names it.
    case("an unreferenced new helper", {"tool/ci/" + "zz_" + "unref" + ".py": "print(1)\n"}, ALL)

    # Names built from parts, as above, so only tests.yaml references them.
    def in_android_steps(text, step):
        start = text.index("\n  android:\n")
        at = text.index("\n    steps:\n", start) + len("\n    steps:\n")
        return text[:at] + step + text[at:]
    folder = "tool/ci/" + "zz_" + "dirref"
    impl = folder + "/lib/" + "impl_" + "x.py"
    # The step names folder/lib, not folder: a first-level directory is also
    # matched by its short name, so only the nested one tests the full path.
    by_dir = s.commit(head, {
        impl: "print(1)\n",
        job_select.WORKFLOW: in_android_steps(wf, f"      - working-directory: {folder}/lib\n        run: ls\n")})
    case("a helper under a nested directory only an android step names", {impl: "print(2)\n"},
         ["android"], base=by_dir)
    top = "tool/ci/" + "zz_" + "topref" + ".py"
    with_top = s.commit(head, {
        top: "print(1)\n",
        job_select.WORKFLOW: in_android_steps(wf, f"      - run: python3 {top}\n").replace(
            "env:\n  TEST_PRESET: all\n", f"env:\n  TEST_PRESET: all\n  ZZ_HELPER: {top}\n", 1)})
    case("a helper the top level of tests.yaml names, and an android step", {top: "print(2)\n"}, ALL,
         base=with_top)
    # Root files.
    case("new root file", {"zz.txt": "x\n"}, ALL)
    case("root README", {"README.md": edit(s, head, "README.md")}, [])
    case("docs image", {"docs/zz.png": "x\n"}, [])
    case("codecov.yml", {"codecov.yml": edit(s, head, "codecov.yml", "\n# x\n")}, [])
    case(".gitattributes", {".gitattributes": edit(s, head, ".gitattributes", "\n# x\n")}, ALL)
    # Merge groups: the queue tests base_sha..head_sha, the combined diff of
    # every PR in the group, each PR a commit on top of the last.
    def group(cid, prs, expected):
        tip = head
        for changes in prs:
            tip = s.commit(tip, changes)
        cases.append((cid, head, tip, expected if isinstance(expected, Fallback) else sorted(expected), None))
    group("merge group: oidc_android lib, then oidc_web lib",
          [{android_lib: edit(s, head, android_lib)}, {web_lib: edit(s, head, web_lib)}],
          ["android", "web"])
    group("merge group: docs, then an oidc_core unit test",
          [{"README.md": edit(s, head, "README.md")}, {"packages/oidc_core/test/zz_test.dart": "void main() {}\n"}],
          [])
    group("merge group: oidc_android lib, then a Swift source",
          [{android_lib: edit(s, head, android_lib)}, {swift: edit(s, head, swift)}],
          ["android", "apple"])
    group("merge group: oidc_linux lib, then a PR that reverts it",
          [{linux_lib: edit(s, head, linux_lib)}, {linux_lib: s.read(head, linux_lib)}],
          FALLBACK)
    group("merge group: oidc_cli, then the example's ios runner",
          [{cli_lib: edit(s, head, cli_lib)}, {"packages/oidc/example/ios/zz.txt": "x\n"}],
          ["apple"])
    # Unclear inputs.
    cases.append(("empty diff", head, head, FALLBACK, None))
    cases.append(("all-zero base", "0" * 40, head, FALLBACK, None))
    cases.append(("unknown revision", "0123456789abcdef0123456789abcdef01234567", head, FALLBACK, None))
    return cases


def pr_cases(scratch):
    """[(id, base, head, expected, None)] where `expected` is what a pull
    request runs: a group only when the diff touches that platform's own code
    or its test setup. Built on HEAD."""
    head = git("rev-parse", "HEAD").decode().strip()
    s = scratch
    cases = []

    def case(cid, paths, expected):
        changes = {p: edit(s, head, p, "\n# changed\n") if text is None else text
                   for p, text in paths.items()}
        cases.append((cid, head, s.commit(head, changes), sorted(expected), None))

    def lib(package):
        return first(s, head, f"packages/{package}/lib/")

    # Shared Dart code: the merge queue runs the device tests.
    for package in ["oidc", "oidc_core", "oidc_platform_interface", "oidc_default_store",
                    "x509_plus", "jose_plus", "crypto_keys_plus", "pointycastle_plus"]:
        case(f"pr: shared {package} lib", {lib(package): None}, [])
    # A platform's own package.
    for package, expected in [("oidc_android", ["android"]), ("oidc_darwin", ["apple"]),
                              ("oidc_linux", ["linux"]), ("oidc_windows", ["windows"]),
                              ("oidc_web", ["web"]), ("oidc_web_core", ["web"]),
                              ("oidc_desktop", ["linux", "windows"]),
                              ("oidc_loopback_listener", ["apple", "linux", "windows"])]:
        case(f"pr: platform {package} lib", {lib(package): None}, expected)
    case("pr: shared and platform code", {lib("oidc_core"): None, lib("oidc_android"): None}, ["android"])
    case("pr: a platform package's pubspec", {"packages/oidc_android/pubspec.yaml": None}, ["android"])
    # A shared pubspec can bring in native code: unsure, so everything.
    case("pr: a shared package's pubspec", {"packages/oidc_core/pubspec.yaml": None}, ALL)
    case("pr: the root pubspec", {"pubspec.yaml": None}, ALL)
    case("pr: the example's pubspec", {"packages/oidc/example/pubspec.yaml": None}, ALL)
    case("pr: unrecognised file in a shared package", {"packages/oidc_core/zz.cfg": "x\n"}, ALL)
    case("pr: a new package", {"packages/oidc_new/lib/a.dart": "int a = 1;\n"}, ALL)
    case("pr: a shared package's native directory", {"packages/oidc_core/android/zz.kt": "class Z\n"}, ["android"])
    # Test setup.
    case("pr: the shared E2E harness", {SHARED: None}, ALL)
    case("pr: a patrol test", {PATROL_APP: None}, ALL)
    case("pr: the example's ios runner and oidc_core", {"packages/oidc/example/ios/zz.txt": "x\n",
                                                        lib("oidc_core"): None}, ["apple"])
    case("pr: the reusable macOS workflow", {".github/workflows/macos_integration.yaml": None}, ["apple"])
    case("pr: a helper the android job runs", {"tool/ci/sdk_package_revision.py": None}, ["android"])
    case("pr: a composite action", {".github/actions/integration_test_base/action.yaml": None}, ALL)
    case("pr: the selection itself", {"tool/ci/job_select.py": None}, ALL)
    cases.append(("pr: unknown revision", "0123456789abcdef0123456789abcdef01234567", head, FALLBACK, None))
    return cases


def fetch_objects(commits):
    """CI clones without blobs, and git then fetches each one when it is first
    read. A failed fetch there makes the selection answer "every group", so
    fetch what `commits` hold up front, and fail with git's own error."""
    listed = git("rev-list", "--objects", "--missing=print", "--no-walk", *commits)
    missing = [line[1:] for line in listed.split() if line.startswith(b"?")]
    if not missing:
        return
    remote = git("config", "--name-only", "--get-regexp", r"^remote\..*\.promisor$").decode().split(".")[1]
    r = subprocess.run(["git", "-c", "fetch.negotiationAlgorithm=noop", "fetch", remote, "--no-tags",
                        "--no-write-fetch-head", "--recurse-submodules=no", "--filter=blob:none", "--stdin"],
                       cwd=ROOT, input=b"\n".join(missing) + b"\n", capture_output=True)
    if r.returncode != 0:
        raise RuntimeError(f"cannot fetch {len(missing)} objects of the replayed commits: "
                           f"{r.stderr.decode(errors='replace').strip()}")


def replayed_cases():
    with open(FIXTURE, encoding="utf-8") as f:
        data = json.load(f)
    fetch_objects([c[k] for c in data["replayed_prs"] for k in ("base", "head")])
    return [(f"#{c['pr']} {c['title']}", c["base"], c["head"], sorted(c["expected"]), None)
            for c in data["replayed_prs"]]


def run_fixture(module, cases, env=None, key="groups"):
    """[(case id, expected, actual, unclear)] for every case `module` gets wrong."""
    repo = module.Repo(ROOT, env=env)
    wrong = []
    for cid, base, head, expected, policy in cases:
        result = module.select(repo, base, head, policy=policy)
        actual = sorted(g for g, v in result[key].items() if v)
        fell_back = result["unclear"] is not None
        if actual != expected or fell_back != isinstance(expected, Fallback):
            wrong.append((cid, expected, actual, result["unclear"]))
    return wrong


class FixtureTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.scratch = Scratch()
        cls.adversarial = adversarial_cases(cls.scratch)

    @classmethod
    def tearDownClass(cls):
        cls.scratch.cleanup()

    def test_replayed_prs_select_exactly_the_reviewed_groups(self):
        cases = replayed_cases()
        self.assertEqual(len(cases), 40)
        self.assertEqual(run_fixture(job_select, cases), [])

    def test_adversarial_cases_select_exactly_the_expected_groups(self):
        self.assertEqual(run_fixture(job_select, self.adversarial, self.scratch.env), [])

    def test_pull_requests_run_only_the_platforms_a_diff_touches(self):
        cases = pr_cases(self.scratch)
        self.assertEqual(run_fixture(job_select, cases, self.scratch.env, key="pr_groups"), [])

    def test_a_pull_request_never_runs_a_group_the_queue_would_not(self):
        repo = job_select.Repo(ROOT, env=self.scratch.env)
        for cid, base, head, _, policy in self.adversarial + replayed_cases() + pr_cases(self.scratch):
            r = job_select.select(repo, base, head, policy=policy)
            for g in job_select.GROUPS:
                self.assertLessEqual(r["pr_groups"][g], r["groups"][g], (cid, g))

    def test_every_job_a_pull_request_skips_runs_in_the_merge_group(self):
        # The safety argument: the same diff, asked as a merge_group, runs
        # exactly what selection names, including what the PR left out.
        repo = job_select.Repo(ROOT, env=self.scratch.env)
        deferred_somewhere = set()
        for cid, base, head, _, policy in self.adversarial + replayed_cases() + pr_cases(self.scratch):
            with self.subTest(cid):
                r = json.dumps(job_select.select(repo, base, head, policy=policy))
                pr, s = job_select.decide(env(SELECT=r))
                mg, _ = job_select.decide(env(SELECT=r, EVENT="merge_group", ACTION="checks_requested"))
                left = json.loads(pr["selection"])["deferred"]
                self.assertEqual(left, [g for g in job_select.GROUPS if mg[g] == "true" and pr[g] == "false"])
                self.assertEqual({g: mg[g] == "true" for g in job_select.GROUPS}, json.loads(r)["groups"])
                deferred_somewhere.update(left)
        self.assertEqual(deferred_somewhere, set(job_select.GROUPS))

    def test_expected_sets_map_to_real_jobs(self):
        policy = job_select.load_policy()
        jobs = {j for js in policy["groups"].values() for j in js}
        self.assertEqual(jobs, {"android", "darwin-coordinator", "ios", "ios-queue",
                                "macos", "macos-queue", "linux", "windows", "web"})

    def test_selection_reports_every_path_and_its_rule(self):
        _, base, head, _, _ = next(c for c in self.adversarial if c[0] == "oidc_android and oidc_web lib")
        r = job_select.select(job_select.Repo(ROOT, env=self.scratch.env), base, head)
        self.assertIsNone(r["unclear"])
        self.assertEqual(len(r["paths"]), 2)
        for p in r["paths"]:
            self.assertEqual(p["status"], "M")
            self.assertTrue(p["rule"])

    def test_cli_select_prints_json(self):
        _, base, head, expected, _ = next(c for c in self.adversarial if c[0] == "oidc_darwin lib")
        r = subprocess.run([sys.executable, os.path.join(HERE, "job_select.py"), "select", base, head],
                           cwd=ROOT, env=self.scratch.env, capture_output=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        out = json.loads(r.stdout)
        self.assertEqual(sorted(g for g, v in out["groups"].items() if v), expected)


class FailSafeTest(unittest.TestCase):
    """Broken inputs select everything rather than nothing."""

    @classmethod
    def setUpClass(cls):
        # Built here, not HEAD~1..HEAD: what HEAD changes decides whether yq
        # or the policy is consulted at all.
        cls.s = s = Scratch()
        cls.base = git("rev-parse", "HEAD").decode().strip()
        workflow = s.read(cls.base, job_select.WORKFLOW)
        android = "    if: ${{ needs.changes.outputs.android == 'true' }}\n"
        assert workflow.count(android) == 1
        cls.head = s.commit(cls.base, {job_select.WORKFLOW: workflow.replace(
            android, android + "    continue-on-error: false\n")})

    @classmethod
    def tearDownClass(cls):
        cls.s.cleanup()

    def select(self, **kw):
        return job_select.select(job_select.Repo(ROOT, env=self.s.env), self.base, self.head, **kw)

    def test_the_unbroken_selection_is_narrow(self):
        r = self.select()
        self.assertIsNone(r["unclear"])
        self.assertEqual(r["groups"], {g: g == "android" for g in job_select.GROUPS})

    def test_yq_failure_selects_everything(self):
        saved = job_select.parse_yaml
        try:
            def broken(*_a, **_k):
                raise job_select.Unclear("yq is broken")
            job_select.parse_yaml = broken
            r = self.select()
        finally:
            job_select.parse_yaml = saved
        self.assertIn("yq is broken", r["unclear"])
        self.assertEqual(r["groups"], {g: True for g in job_select.GROUPS})

    def test_unexpected_status_selects_everything(self):
        class FakeRepo(job_select.Repo):
            def commit(self, rev):
                return rev

            def diff(self, base, head):
                return [("X", "packages/oidc_cli/lib/a.dart")]
        r = job_select.select(FakeRepo(ROOT), "a", "b")
        self.assertEqual(r["groups"], {g: True for g in job_select.GROUPS})

    def test_bad_policy_selects_everything(self):
        r = self.select(policy={"groups": {}})
        self.assertIn("no_group", r["unclear"])
        self.assertEqual(r["groups"], {g: True for g in job_select.GROUPS})


def env(**kw):
    base = {"CODE": "true", "E2E": "true", "EVENT": "pull_request", "ACTION": "synchronize",
            "REF": "refs/pull/1/merge", "REF_TYPE": "branch", "SELECT": "", "QUEUE": "", "PR_LABELS": "[]"}
    base.update(kw)
    return base


def sel(*groups, pr=None):
    """A `select` answer; `pr` is what the pull request itself touches
    (default: the same groups)."""
    pr = groups if pr is None else pr
    return json.dumps({"base": "b", "head": "h", "unclear": None,
                       "groups": {g: g in groups for g in job_select.GROUPS},
                       "pr_groups": {g: g in pr for g in job_select.GROUPS}})


class MergeQueueRangeTest(unittest.TestCase):
    """Which range a merge_group run diffs. With stacked queue entries,
    merge_group.base_sha is the previous entry's head, not main, and under
    HEADGREEN the head entry's run gates every entry under it. So the range
    starts at the merge base of main (fetched at run time) and the group's
    head: everything in the group that main does not have yet."""

    @classmethod
    def setUpClass(cls):
        cls.s = s = Scratch()
        cls.main = git("rev-parse", "HEAD").decode().strip()
        android = first(s, cls.main, "packages/oidc_android/lib/")
        web = first(s, cls.main, "packages/oidc_web/lib/")
        cls.a = s.commit(cls.main, {android: edit(s, cls.main, android)})       # entry 1
        cls.b = s.commit(cls.a, {web: edit(s, cls.main, web)})                  # entry 2, on A
        cls.docs = s.commit(cls.a, {"README.md": edit(s, cls.main, "README.md")})  # docs on A
        cls.repo = job_select.Repo(ROOT, env=s.env)

    @classmethod
    def tearDownClass(cls):
        cls.s.cleanup()

    def groups(self, base, head):
        r = job_select.select(self.repo, base, head)
        out, _ = job_select.decide(env(SELECT=json.dumps(r), EVENT="merge_group", ACTION="checks_requested",
                                       CODE=self.code(base, head), E2E="true"))
        return sorted(g for g in job_select.GROUPS if out[g] == "true")

    def code(self, base, head):
        r = subprocess.run([shutil.which("bash") or "bash", os.path.join(HERE, "code_changed.sh"), base, head], cwd=ROOT,
                           env=self.s.env, capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip()

    def test_the_event_base_sha_covers_only_the_newest_entry(self):
        # What GitHub sends for entry 2: base_sha = A. This is the bug.
        self.assertEqual(self.groups(self.a, self.b), ["web"])

    def test_a_stacked_entry_diffs_from_main_and_selects_the_whole_group(self):
        base = job_select.merge_group_base(self.repo, self.main, self.b)
        self.assertEqual(base, self.main)
        self.assertEqual(self.groups(base, self.b), ["android", "web"])

    def test_a_docs_entry_on_a_code_entry_keeps_the_code_entry(self):
        self.assertEqual(self.code(self.a, self.docs), "false")  # the event's range
        base = job_select.merge_group_base(self.repo, self.main, self.docs)
        self.assertEqual(self.code(base, self.docs), "true")
        self.assertEqual(self.groups(base, self.docs), ["android"])

    def test_an_entry_that_landed_alone_is_left_out(self):
        # A merged on its own (main is now A), so B's run covers only B.
        base = job_select.merge_group_base(self.repo, self.a, self.b)
        self.assertEqual(base, self.a)
        self.assertEqual(self.groups(base, self.b), ["web"])

    def test_no_range_fails_closed(self):
        for main, head in [(self.b, self.b), (self.b, self.a),
                           ("refs/remotes/origin/no-such-branch", self.b),
                           (self.main, "0123456789abcdef0123456789abcdef01234567")]:
            with self.subTest(main=main, head=head):
                with self.assertRaises(job_select.Unclear):
                    job_select.merge_group_base(self.repo, main, head)

    def test_cli_prints_the_base_or_fails(self):
        cli = [sys.executable, os.path.join(HERE, "job_select.py"), "merge-group-base"]
        r = subprocess.run(cli + [self.main, self.b], cwd=ROOT, env=self.s.env, capture_output=True, text=True)
        self.assertEqual((r.returncode, r.stdout.strip()), (0, self.main), r.stderr)
        r = subprocess.run(cli + [self.b, self.b], cwd=ROOT, env=self.s.env, capture_output=True, text=True)
        self.assertEqual((r.returncode, r.stdout), (1, ""))

    def test_the_workflow_diffs_merge_groups_from_main(self):
        with open(os.path.join(ROOT, job_select.WORKFLOW), encoding="utf-8") as f:
            wf = f.read()
        steps = {st.get("id"): st for st in job_select.parse_yaml(wf.encode())["jobs"]["changes"]["steps"]}
        run = steps["range"]["run"]
        self.assertIn("job_select.py merge-group-base", run)
        self.assertNotIn("base=$MG_BASE", run)


def lint_problems(read):
    """Why depend_on_referenced_packages might not fail analyze, given
    `read(path)` -> text or None. The package map follows declared
    dependencies only; in a pub workspace an undeclared import still
    resolves, and this lint is what rejects it."""
    import yaml
    problems = []
    root = yaml.safe_load(read("pubspec.yaml"))
    script = ((root.get("melos") or {}).get("scripts") or {}).get("analyze") or {}
    if (script.get("exec") if isinstance(script, dict) else script) != "dart analyze":
        problems.append(f"melos analyze is {script!r}, not `dart analyze` in each package")
    for member in root["workspace"]:
        text = read(f"{member}/analysis_options.yaml")
        if text is None:
            problems.append(f"{member} has no analysis_options.yaml")
            continue
        opts = yaml.safe_load(text) or {}
        severity = ((opts.get("analyzer") or {}).get("errors") or {}).get("depend_on_referenced_packages")
        if severity != "error":
            problems.append(f"{member}: depend_on_referenced_packages is {severity!r}, not error")
        rules = (opts.get("linter") or {}).get("rules")
        on = (rules.get("depend_on_referenced_packages") is True if isinstance(rules, dict)
              else isinstance(rules, list) and "depend_on_referenced_packages" in rules)
        if not on:
            problems.append(f"{member}: depend_on_referenced_packages is not enabled")
    return problems


class AnalysisOptionsTest(unittest.TestCase):
    def test_undeclared_imports_fail_analyze_in_every_member(self):
        def read(path):
            full = os.path.join(ROOT, path)
            if not os.path.exists(full):
                return None
            with open(full, encoding="utf-8") as f:
                return f.read()
        self.assertEqual(lint_problems(read), [])

    def test_ci_runs_the_analyze_script(self):
        with open(os.path.join(ROOT, job_select.WORKFLOW), encoding="utf-8") as f:
            jobs = job_select.parse_yaml(f.read().encode())["jobs"]
        runs = [st.get("run", "") for st in jobs["unit_core"]["steps"]]
        self.assertIn("melos run analyze", [r.strip() for r in runs])


class DecideTest(unittest.TestCase):
    def answers(self, **kw):
        outputs, _ = job_select.decide(env(**kw))
        return {k: v for k, v in outputs.items() if k != "selection"}, json.loads(outputs["selection"])

    def test_pull_request_runs_the_selected_groups(self):
        for action in ["opened", "synchronize", "reopened"]:
            with self.subTest(action=action):
                out, s = self.answers(ACTION=action, SELECT=sel("android", "web"))
                self.assertEqual(out, {"code": "true", "e2e": "true", "android": "true",
                                       "apple": "false", "linux": "false", "windows": "false",
                                       "web": "true"})
                self.assertEqual(s["mode"], "pr")

    def test_docs_or_comment_only_pull_request_runs_no_group(self):
        out, _ = self.answers(E2E="false", SELECT=sel(*job_select.GROUPS))
        self.assertEqual({g: out[g] for g in job_select.GROUPS}, {g: "false" for g in job_select.GROUPS})
        out, _ = self.answers(CODE="false", E2E="false", SELECT=sel())
        self.assertEqual(out["code"], "false")

    def test_pull_request_without_selection_runs_everything(self):
        out, s = self.answers(SELECT="")
        self.assertEqual({g: out[g] for g in job_select.GROUPS}, {g: "true" for g in job_select.GROUPS})
        self.assertEqual(s["mode"], "full")

    def test_labeled_and_other_events_run_everything(self):
        for kw in [dict(ACTION="labeled"),
                   dict(EVENT="schedule", ACTION=""), dict(EVENT="workflow_dispatch", ACTION=""),
                   dict(EVENT="push", ACTION="", REF="refs/tags/v1.0.0", REF_TYPE="tag")]:
            with self.subTest(**kw):
                out, s = self.answers(SELECT=sel(), CODE="false", E2E="false", **kw)
                self.assertEqual(out, {k: "true" for k in out})
                self.assertEqual(s["mode"], "full")

    MG = dict(EVENT="merge_group", ACTION="checks_requested", REF="refs/heads/gh-readonly-queue/main/pr-1-x")

    def test_merge_group_runs_the_groups_its_combined_diff_selects(self):
        out, s = self.answers(SELECT=sel("android", "web"), **self.MG)
        self.assertEqual(out, {"code": "true", "e2e": "true", "android": "true", "apple": "false",
                               "linux": "false", "windows": "false", "web": "true"})
        self.assertEqual(s["mode"], "queue")
        self.assertEqual(s["would_run"], {g: g in ("android", "web") for g in job_select.GROUPS})
        out, _ = self.answers(SELECT=sel("apple"), **self.MG)
        self.assertEqual({g: out[g] for g in job_select.GROUPS}, {g: str(g == "apple").lower() for g in job_select.GROUPS})

    def test_merge_group_follows_code_and_e2e_like_a_pull_request(self):
        out, _ = self.answers(CODE="true", E2E="false", SELECT=sel(*job_select.GROUPS), **self.MG)
        self.assertEqual(out, {"code": "true", "e2e": "false", **{g: "false" for g in job_select.GROUPS}})
        out, _ = self.answers(CODE="false", E2E="false", SELECT=sel(), **self.MG)
        self.assertEqual(out["code"], "false")

    def test_merge_group_without_a_selection_runs_everything(self):
        out, s = self.answers(SELECT="", CODE="false", E2E="false", **self.MG)
        self.assertEqual(out, {k: "true" for k in out})
        self.assertEqual(s["mode"], "full")

    def test_merge_group_fixture_end_to_end(self):
        # select() over the fixture's merge-group commits, then decide().
        scratch = Scratch()
        try:
            cases = [c for c in adversarial_cases(scratch) if c[0].startswith("merge group:")]
            self.assertEqual(len(cases), 5)
            repo = job_select.Repo(ROOT, env=scratch.env)
            for cid, base, head, expected, _ in cases:
                with self.subTest(cid):
                    r = job_select.select(repo, base, head)
                    out, _ = job_select.decide(env(SELECT=json.dumps(r), **self.MG))
                    self.assertEqual(sorted(g for g in job_select.GROUPS if out[g] == "true"), expected)
            # A diff that cannot be computed runs everything.
            r = job_select.select(repo, "0123456789abcdef0123456789abcdef01234567", "HEAD")
            out, _ = job_select.decide(env(SELECT=json.dumps(r), **self.MG))
            self.assertEqual({g: out[g] for g in job_select.GROUPS}, {g: "true" for g in job_select.GROUPS})
            self.assertTrue(json.loads(out["selection"])["unclear"])
        finally:
            scratch.cleanup()

    def test_an_untested_main_push_runs_everything_even_for_docs(self):
        # code=false alone would skip every job; an untested main push must not.
        push = dict(EVENT="push", ACTION="", REF="refs/heads/main", CODE="false", E2E="false", SELECT=sel())
        for queue in ["", json.dumps({"tested": False, "reason": "no run"})]:
            with self.subTest(queue=queue):
                out, s = self.answers(QUEUE=queue, **push)
                self.assertEqual(out, {k: "true" for k in out})
                self.assertEqual(s["mode"], "full")

    def test_main_push_skips_every_job_only_when_the_queue_tested_it(self):
        push = dict(EVENT="push", ACTION="", REF="refs/heads/main", SELECT=sel("web"))
        out, s = self.answers(QUEUE=json.dumps({"tested": True, "run_id": 7}), **push)
        self.assertEqual({k: out[k] for k in ("code", "e2e", *job_select.GROUPS)},
                         {k: "false" for k in ("code", "e2e", *job_select.GROUPS)})
        self.assertEqual(s["mode"], "tested")
        for queue in ["", json.dumps({"tested": False, "reason": "HTTPError"}), json.dumps({}),
                      json.dumps({"tested": "true"})]:
            with self.subTest(queue=queue):
                out, s = self.answers(QUEUE=queue, **push)
                self.assertEqual(out, {k: "true" for k in out})
                self.assertEqual(s["mode"], "full")

    def test_a_tested_commit_on_another_branch_runs_everything(self):
        out, _ = self.answers(EVENT="push", ACTION="", REF="refs/heads/release",
                              QUEUE=json.dumps({"tested": True}), SELECT=sel())
        self.assertEqual(out, {k: "true" for k in out})

    def test_bad_answers_are_refused(self):
        for kw in [dict(CODE=""), dict(E2E="dart"), dict(CODE="True"), dict(CODE="false", E2E="true"),
                   dict(SELECT=json.dumps({"groups": {"android": True}})),
                   dict(SELECT=json.dumps({"groups": {g: "true" for g in job_select.GROUPS}}))]:
            with self.subTest(**kw):
                with self.assertRaises(ValueError):
                    job_select.decide(env(**kw))

    def test_cocoapods_runs_when_the_pod_build_can_have_changed(self):
        def cocoapods(path, **kw):
            selected = json.loads(sel(*job_select.GROUPS))
            selected["paths"] = [{"path": path}]
            kw = {"EVENT": "merge_group", "SELECT": json.dumps(selected), **kw}
            return self.answers(**kw)[1]["cocoapods"]

        for path in [
            "packages/oidc_darwin/darwin/oidc_darwin.podspec",
            "packages/oidc_darwin/darwin/oidc_darwin/Package.swift",
            "packages/oidc_darwin/darwin/oidc_darwin/Sources/a.swift",
            "packages/oidc_darwin/pubspec.yaml",
            "packages/oidc/example/macos/Podfile",
            "packages/oidc/example/macos/Runner.xcodeproj/project.pbxproj",
            "packages/oidc/example/ios/Runner.xcodeproj/project.pbxproj",
            "packages/oidc/example/pubspec.yaml",
            ".github/workflows/macos_integration.yaml",
            "packages/oidc/example/integration_test/registration_test.dart",
            "packages/oidc/example/integration_test/shared_registration.dart",
            "tool/ci/check_app_strings.py",
            "tool/ci/check_podfile_lock.py",
        ]:
            with self.subTest(path=path):
                self.assertIs(cocoapods(path), True)
        for path in [
            "packages/oidc_darwin/lib/oidc_darwin.dart",
            "packages/oidc_darwin/darwin/coordinator_tests/Package.swift",
            "packages/oidc_darwin/darwin/oidc_darwin.podspec.bak",
            "packages/oidc_core/lib/oidc_core.dart",
        ]:
            with self.subTest(path=path):
                self.assertIs(cocoapods(path), False)

    def test_cocoapods_runs_on_every_full_run(self):
        for event in ["schedule", "workflow_dispatch", "merge_group"]:
            with self.subTest(event=event):
                self.assertIs(self.answers(EVENT=event, SELECT="")[1]["cocoapods"], True)

    def test_cli_decide_writes_outputs(self):
        e = dict(os.environ, **env(SELECT=sel("linux")))
        e.pop("GITHUB_STEP_SUMMARY", None)
        r = subprocess.run([sys.executable, os.path.join(HERE, "job_select.py"), "decide"],
                           env=e, capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        lines = dict(line.split("=", 1) for line in r.stdout.splitlines())
        self.assertEqual(lines["linux"], "true")
        self.assertEqual(lines["web"], "false")
        self.assertEqual(json.loads(lines["selection"])["mode"], "pr")
        r = subprocess.run([sys.executable, os.path.join(HERE, "job_select.py"), "decide"],
                           env=dict(e, CODE="maybe"), capture_output=True, text=True)
        self.assertEqual(r.returncode, 1)
        self.assertIn("::error::", r.stdout)


class PullRequestTest(unittest.TestCase):
    """Pull requests leave device tests for shared Dart changes to the queue."""

    def answers(self, **kw):
        outputs, summary = job_select.decide(env(**kw))
        return outputs, json.loads(outputs["selection"]), "\n".join(summary)

    def runs(self, outputs):
        return [g for g in job_select.GROUPS if outputs[g] == "true"]

    def test_only_the_touched_platforms_run_and_the_summary_names_the_rest(self):
        out, s, summary = self.answers(SELECT=sel(*job_select.GROUPS, pr=["android"]))
        self.assertEqual(self.runs(out), ["android"])
        self.assertEqual((out["code"], out["e2e"], s["mode"]), ("true", "true", "pr"))
        self.assertEqual(s["deferred"], ["apple", "linux", "windows", "web"])
        self.assertEqual(s["would_run"], {g: True for g in job_select.GROUPS})
        self.assertIn("Device tests left to the merge queue", summary)
        for job in ["ios", "macos", "darwin-coordinator", "linux", "windows", "web"]:
            self.assertIn(f"`{job}`", summary)
        self.assertNotIn("`android`", summary)
        self.assertIn(job_select.DEVICE_LABEL, summary)

    def test_nothing_left_says_nothing(self):
        _, s, summary = self.answers(SELECT=sel("web"))
        self.assertEqual(s["deferred"], [])
        self.assertNotIn("left to the merge queue", summary)

    def test_the_label_runs_every_device_job(self):
        for labels in [[job_select.DEVICE_LABEL], ["bug", job_select.DEVICE_LABEL]]:
            out, s, _ = self.answers(SELECT=sel(), PR_LABELS=json.dumps(labels), CODE="true", E2E="false")
            self.assertEqual(self.runs(out), list(job_select.GROUPS))
            self.assertEqual((out["code"], out["e2e"], s["mode"]), ("true", "true", "full"))

    def test_other_labels_do_not(self):
        for labels in ["[]", json.dumps(["ci:self-hosted-mac"]), json.dumps([job_select.DEVICE_LABEL + "-not"])]:
            out, _, _ = self.answers(SELECT=sel("web", pr=[]), PR_LABELS=labels)
            self.assertEqual(self.runs(out), [])

    def test_unreadable_labels_run_everything(self):
        for labels in ["", "null", "{", json.dumps(job_select.DEVICE_LABEL), "[1]"]:
            with self.subTest(labels=labels):
                out, _, _ = self.answers(SELECT=sel("web", pr=[]), PR_LABELS=labels)
                self.assertEqual(self.runs(out), list(job_select.GROUPS))

    def test_without_a_pr_answer_the_selection_runs(self):
        for bad in [None, {}, {"android": False}, {g: "false" for g in job_select.GROUPS}]:
            with self.subTest(bad=bad):
                data = json.loads(sel("web", "linux"))
                data.pop("pr_groups")
                if bad is not None:
                    data["pr_groups"] = bad
                out, s, _ = self.answers(SELECT=json.dumps(data))
                self.assertEqual(self.runs(out), ["linux", "web"])
                self.assertEqual(s["deferred"], [])

    def test_the_queue_main_and_nightly_ignore_the_pr_answer(self):
        none_on_pr = sel("web", "apple", pr=[])
        for kw, expected in [
            (dict(EVENT="merge_group", ACTION="checks_requested"), ["apple", "web"]),
            (dict(EVENT="push", ACTION="", REF="refs/heads/main"), list(job_select.GROUPS)),
            (dict(EVENT="schedule", ACTION=""), list(job_select.GROUPS)),
            (dict(EVENT="workflow_dispatch", ACTION=""), list(job_select.GROUPS)),
        ]:
            with self.subTest(**kw):
                out, s, summary = self.answers(SELECT=none_on_pr, PR_LABELS="null", **kw)
                self.assertEqual(self.runs(out), expected)
                self.assertEqual(s["deferred"], [])
                self.assertNotIn("left to the merge queue", summary)

    def test_ci_gate_passes_the_skips_and_still_fails_a_selected_job(self):
        policy = job_select.load_policy()
        outputs, _, _ = self.answers(SELECT=sel(*job_select.GROUPS, pr=["android"]))
        needs = {"changes": {"result": "success", "outputs": outputs}}
        for group, jobs in policy["groups"].items():
            for job in jobs:
                needs[job] = {"result": "success" if outputs[group] == "true" else "skipped"}

        def gate(n):
            return subprocess.run(
                [shutil.which("bash") or "bash", os.path.join(HERE, "ci_gate.sh"), "results",
                 job_select.POLICY_PATH, "pull_request"],
                input=json.dumps(n).encode(), capture_output=True).returncode

        self.assertEqual(gate(needs), 0)
        for result in ["failure", "cancelled", "skipped"]:
            with self.subTest(result=result):
                self.assertEqual(gate(dict(needs, android={"result": result})), 1)
        self.assertEqual(gate({k: v for k, v in needs.items() if k != "changes"}), 1)

    def test_the_workflow_passes_the_labels(self):
        with open(os.path.join(ROOT, job_select.WORKFLOW), encoding="utf-8") as f:
            jobs = job_select.parse_yaml(f.read().encode())["jobs"]
        step = next(st for st in jobs["changes"]["steps"] if st.get("id") == "decide")
        self.assertEqual(step["env"]["PR_LABELS"], "${{ toJSON(github.event.pull_request.labels.*.name) }}")


SHA = "a" * 40


class QueueTestedTest(unittest.TestCase):
    def fake(self, runs, jobs):
        calls = []

        def get(url, token):
            calls.append(url)
            if "/workflows/tests.yaml/runs?" in url:
                return {"workflow_runs": runs}
            page = int(url.rsplit("page=", 1)[1])
            batch = jobs[(page - 1) * 100:page * 100]
            return {"total_count": len(jobs), "jobs": batch}
        return get, calls

    def run_(self, **kw):
        run = dict(id=1, head_sha=SHA, event="merge_group", conclusion="success",
                   path=".github/workflows/tests.yaml")
        run.update(kw)
        return run

    def ask(self, runs, jobs, sha=SHA, token="t"):
        get, calls = self.fake(runs, jobs)
        return job_select.queue_tested(sha, "o/r", token, get=get), calls

    GATE = {"name": "ci-gate", "conclusion": "success"}

    def test_a_passing_merge_group_run_counts(self):
        out, calls = self.ask([self.run_()], [{"name": "a", "conclusion": "success"}] * 3 + [self.GATE])
        self.assertEqual(out["tested"], True)
        self.assertIn("event=merge_group", calls[0])
        self.assertIn(f"head_sha={SHA}", calls[0])

    def test_groups_the_queue_skipped_still_count_when_ci_gate_passed(self):
        # The queue selects too; ci-gate is what checked every skip was allowed.
        out, _ = self.ask([self.run_()], [{"name": "a", "conclusion": "success"},
                                          {"name": "ios (heavy)", "conclusion": "skipped"}, self.GATE])
        self.assertEqual(out["tested"], True)

    def test_jobs_are_paged(self):
        out, calls = self.ask([self.run_()], [{"name": "a", "conclusion": "success"}] * 150
                              + [self.GATE, {"name": "z", "conclusion": "failure"}])
        self.assertEqual(out["tested"], False)
        self.assertEqual(len(calls), 3)

    def test_anything_less_does_not_count(self):
        ok = [{"name": "a", "conclusion": "success"}, self.GATE]
        for runs, jobs in [
            ([], ok),
            ([self.run_(head_sha="b" * 40)], ok),
            ([self.run_(event="pull_request")], ok),
            ([self.run_(conclusion="failure")], ok),
            ([self.run_(path=".github/workflows/other.yaml")], ok),
            ([self.run_()], []),
            ([self.run_()], ok[:1] + [{"name": "ios (heavy)", "conclusion": "skipped"}]),
            ([self.run_()], ok[:1]),
            ([self.run_()], ok[:1] + [{"name": "ci-gate", "conclusion": "skipped"}]),
            ([self.run_()], ok[:1] + [{"name": "ci-gate", "conclusion": "failure"}]),
            ([self.run_()], ok + [{"name": "web", "conclusion": "cancelled"}]),
            ([self.run_()], ok + [{"name": "web", "conclusion": "failure"}]),
            ([self.run_()], ok + [{"name": "web", "conclusion": None}]),
        ]:
            with self.subTest(runs=runs, jobs=jobs):
                self.assertEqual(self.ask(runs, jobs)[0]["tested"], False)

    def test_bad_input_and_api_errors_do_not_count(self):
        self.assertEqual(self.ask([self.run_()], [], sha="HEAD")[0]["tested"], False)
        self.assertEqual(self.ask([self.run_()], [], token="")[0]["tested"], False)
        import urllib.error

        def boom(url, token):
            raise urllib.error.URLError("down")
        self.assertEqual(job_select.queue_tested(SHA, "o/r", "t", get=boom)["tested"], False)

        def garbage(url, token):
            return {"workflow_runs": [None]}
        self.assertEqual(job_select.queue_tested(SHA, "o/r", "t", get=garbage)["tested"], False)


class LastGreenNightlyTest(unittest.TestCase):
    """The nightly's range starts at the last green nightly, so the escape
    log can say which failures no change since then would have selected."""

    def ask(self, runs, sha_ok=True):
        calls = []

        def get(url, token):
            calls.append(url)
            return {"workflow_runs": runs}
        return job_select.last_green_nightly("o/r", "t", get=get), calls

    def run_(self, **kw):
        run = dict(id=9, head_sha=SHA, event="schedule", conclusion="success", head_branch="main",
                   path=".github/workflows/tests.yaml")
        run.update(kw)
        return run

    def test_the_newest_green_nightly_on_main(self):
        out, calls = self.ask([self.run_(), self.run_(id=8, head_sha="b" * 40)])
        self.assertEqual(out, {"sha": SHA, "run_id": 9})
        for part in ["event=schedule", "status=success", "branch=main", "/workflows/tests.yaml/runs"]:
            self.assertIn(part, calls[0])

    def test_anything_else_is_unknown(self):
        for runs in [[], [self.run_(event="push")], [self.run_(conclusion="failure")],
                     [self.run_(head_branch="other")], [self.run_(head_sha="HEAD")],
                     [self.run_(path=".github/workflows/x.yaml")], [None]]:
            with self.subTest(runs=runs):
                out, _ = self.ask(runs)
                self.assertIsNone(out["sha"])
                self.assertTrue(out["reason"])

    def test_errors_and_no_token_are_unknown(self):
        def boom(url, token):
            raise OSError("down")
        self.assertIsNone(job_select.last_green_nightly("o/r", "t", get=boom)["sha"])
        self.assertIsNone(job_select.last_green_nightly("o/r", "", get=boom)["sha"])

    def test_the_workflow_gives_the_nightly_that_range(self):
        with open(os.path.join(ROOT, job_select.WORKFLOW), encoding="utf-8") as f:
            steps = job_select.parse_yaml(f.read().encode())["jobs"]["changes"]["steps"]
        ids = [st.get("id") for st in steps]
        self.assertLess(ids.index("nightly"), ids.index("range"))
        nightly = steps[ids.index("nightly")]
        self.assertEqual(nightly["if"], "github.event_name == 'schedule'")
        self.assertIn("job_select.py last-green-nightly", nightly["run"])
        run = steps[ids.index("range")]["run"]
        self.assertIn("schedule/*)", run)
        self.assertIn("merge-base --is-ancestor", run)


class EscapesTest(unittest.TestCase):
    def needs(self, **results):
        jobs = ["changes", "unit_core", "android", "ios", "macos", "darwin-coordinator", "linux",
                "windows", "web", "upload-coverage"]
        return {j: {"result": results.get(j.replace("-", "_"), "success")} for j in jobs}

    def log(self, needs, mode="full", would_run=None):
        selection = {"mode": mode, "base": "b", "head": "h", "would_run": would_run}
        return job_select.escapes(needs, selection, job_select.load_policy(), "merge_group", SHA)

    def test_failure_in_a_group_selection_would_skip_is_an_escape(self):
        would = {g: g == "web" for g in job_select.GROUPS}
        log = self.log(self.needs(ios="failure", web="failure", unit_core="failure"), would_run=would)
        self.assertEqual([e["job"] for e in log["escapes"]], ["ios"])
        self.assertEqual(log["escapes"][0]["group"], "apple")
        self.assertEqual(sorted(f["job"] for f in log["failed_heavy_jobs"]), ["ios", "web"])

    def test_a_green_full_run_has_no_escapes(self):
        log = self.log(self.needs(), would_run={g: False for g in job_select.GROUPS})
        self.assertEqual(log["escapes"], [])
        self.assertEqual(log["schema"], 1)

    def test_cancellations_are_recorded_but_are_not_escapes(self):
        log = self.log(self.needs(android="cancelled"), would_run={g: False for g in job_select.GROUPS})
        self.assertEqual(log["escapes"], [])
        self.assertEqual(log["failed_heavy_jobs"][0]["result"], "cancelled")

    def test_a_nightly_with_a_range_reports_escapes(self):
        log = job_select.escapes(self.needs(windows="failure"),
                                 {"mode": "full", "base": "b", "head": "h",
                                  "would_run": {g: False for g in job_select.GROUPS}},
                                 job_select.load_policy(), "schedule", SHA)
        self.assertEqual([e["job"] for e in log["escapes"]], ["windows"])

    def test_no_answer_without_a_full_run_or_a_range(self):
        self.assertIsNone(self.log(self.needs(ios="failure"), mode="pr",
                                   would_run={g: False for g in job_select.GROUPS})["escapes"])
        self.assertIsNone(self.log(self.needs(ios="failure"), would_run=None)["escapes"])

    def test_cli_writes_the_log_file(self):
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "log.json")
            e = dict(os.environ, NEEDS=json.dumps(self.needs(linux="failure")),
                     SELECTION=json.dumps({"mode": "full", "would_run": {g: False for g in job_select.GROUPS}}),
                     EVENT="schedule", SHA=SHA, ESCAPE_LOG=out)
            r = subprocess.run([sys.executable, os.path.join(HERE, "job_select.py"), "escapes"],
                               env=e, capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stderr)
            with open(out, encoding="utf-8") as f:
                log = json.load(f)
            self.assertEqual([x["job"] for x in log["escapes"]], ["linux"])
            self.assertIn("::warning::selection escape: linux", r.stdout)
            r = subprocess.run([sys.executable, os.path.join(HERE, "job_select.py"), "escapes"],
                               env=dict(e, SELECTION="[]"), capture_output=True, text=True)
            self.assertEqual(r.returncode, 1)


class CheckTest(unittest.TestCase):
    """job_select.py check, the completeness check."""

    @classmethod
    def setUpClass(cls):
        cls.repo = job_select.Repo(ROOT)
        cls.policy = job_select.load_policy()
        cls.jobs = job_select.read_yaml(cls.repo, "HEAD", job_select.WORKFLOW)["jobs"]

    def problems(self, jobs=None, policy=None):
        return job_select.check(self.repo, "HEAD", jobs or self.jobs, policy or self.policy)[0]

    def test_this_repository_is_complete(self):
        problems, counts, groups = job_select.check(self.repo, "HEAD", self.jobs, self.policy)
        self.assertEqual(problems, [])
        tracked = len(git("ls-files", "-z").split(b"\0")) - 1
        self.assertEqual(sum(counts.values()), tracked)
        members = len(job_select.read_yaml(self.repo, "HEAD", "pubspec.yaml")["workspace"])
        self.assertEqual(len(groups), members)
        self.assertEqual(groups["oidc_darwin"], ["apple"])

    def test_a_platform_package_the_workspace_lacks_fails(self):
        old = job_select.PLATFORM_PACKAGES
        job_select.PLATFORM_PACKAGES = dict(old, oidc_gone=frozenset({"web"}))
        try:
            self.assertIn("PLATFORM_PACKAGES names oidc_gone, which is not a workspace member",
                          self.problems())
        finally:
            job_select.PLATFORM_PACKAGES = old

    def test_a_job_outside_every_group_fails(self):
        jobs = dict(self.jobs, zz={"runs-on": "x"})
        self.assertIn("job zz is in no group, no_group or the selection jobs", self.problems(jobs))

    def test_a_heavy_job_with_the_wrong_if_fails(self):
        jobs = dict(self.jobs, ios=dict(self.jobs["ios"], **{"if": "${{ needs.changes.outputs.e2e == 'true' }}"}))
        self.assertTrue(any(p.startswith("ios: if must be") for p in self.problems(jobs)))
        jobs = dict(self.jobs, web=dict(self.jobs["web"], needs=["changes", "unit_core"]))
        self.assertTrue(any(p.startswith("web: needs must be") for p in self.problems(jobs)))

    def test_a_direct_job_and_its_queue_twin_split_on_the_event_only(self):
        plain = "${{ needs.changes.outputs.apple == 'true' }}"
        for name in ("ios", "ios-queue"):
            with self.subTest(job=name):
                # Without the event condition both copies would run.
                jobs = dict(self.jobs, **{name: dict(self.jobs[name], **{"if": plain})})
                self.assertTrue(any(p.startswith(f"{name}: if must be")
                                    for p in self.problems(jobs)))
        # A job with no twin may not narrow itself by event.
        narrowed = dict(self.jobs["web"], **{
            "if": "${{ github.event_name != 'merge_group' && needs.changes.outputs.web == 'true' }}"})
        self.assertTrue(any(p.startswith("web: if must be")
                            for p in self.problems(dict(self.jobs, web=narrowed))))

    def test_a_policy_job_missing_from_tests_yaml_fails(self):
        jobs = {k: v for k, v in self.jobs.items() if k != "darwin-coordinator"}
        self.assertIn("the policy names job darwin-coordinator, which tests.yaml lacks", self.problems(jobs))

    def test_an_integration_test_entrypoint_outside_macos_fails(self):
        linux = json.loads(json.dumps(self.jobs["linux"]))
        linux["steps"].append({"run": "flutter test integration_test/app_test.dart"})
        self.assertTrue(any(p.startswith("linux runs an integration_test/ entrypoint")
                            for p in self.problems(dict(self.jobs, linux=linux))))


class CoverageFlagsTest(unittest.TestCase):
    SCRIPT = os.path.join(HERE, "coverage_flags.py")

    def run_(self, files, groups):
        with tempfile.TemporaryDirectory() as d:
            idir = os.path.join(d, "cov")
            os.makedirs(idir)
            for name, text in files.items():
                with open(os.path.join(idir if name != "unit" else d, name if name != "unit" else "unit.info"),
                          "w", encoding="utf-8") as f:
                    f.write(text)
            out = os.path.join(d, "flags")
            g = {k: "true" if k in groups else "false" for k in ["android", "apple", "linux", "windows", "web"]}
            step = os.path.join(d, "step-summary.md")
            r = subprocess.run([sys.executable, self.SCRIPT, idir, os.path.join(d, "unit.info"), out],
                               env=dict(os.environ, E2E_GROUPS=json.dumps(g), GITHUB_STEP_SUMMARY=step),
                               capture_output=True, text=True)
            self.step_summary = ""
            if os.path.exists(step):
                with open(step, encoding="utf-8") as f:
                    self.step_summary = f.read()
            written = {}
            if os.path.isdir(out):
                for n in os.listdir(out):
                    with open(os.path.join(out, n), encoding="utf-8") as f:
                        written[n] = f.read()
            return r, written

    REC = "SF:packages/oidc_core/lib/a.dart\nDA:1,1\nend_of_record\n"

    def test_each_group_gets_its_own_lcov(self):
        r, w = self.run_({"unit": "SF:packages/oidc_core/lib/a.dart\nend_of_record\n",
                          "android-basic-api33-coverage.info": self.REC,
                          "ios-heavy-coverage.info": self.REC, "macos-all-coverage.info": self.REC,
                          "web-coverage.info": self.REC}, ["android", "apple", "web"])
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(sorted(w), ["android.info", "apple.info", "unit.info"] + ["web.info"])
        self.assertIn("SF:packages/oidc_core/lib/a.dart\n", w["android.info"])
        self.assertEqual(w["apple.info"].count("SF:"), 2)

    def test_a_group_that_ran_without_coverage_fails(self):
        r, _ = self.run_({"unit": "", "ios-heavy-coverage.info": self.REC}, ["apple"])
        self.assertEqual(r.returncode, 1)
        self.assertIn("no macos-*coverage.info", r.stdout)

    def test_a_group_that_ran_with_no_file_at_all_fails(self):
        r, _ = self.run_({"unit": self.REC}, ["android"])
        self.assertEqual(r.returncode, 1)
        self.assertIn("android ran, but there is no android-*coverage.info", r.stdout)

    def test_an_empty_lcov_fails(self):
        r, _ = self.run_({"unit": "", "linux-basic-coverage.info": "TN:\n"}, ["linux"])
        self.assertEqual(r.returncode, 1)
        self.assertIn("has no SF: records", r.stdout)

    def test_coverage_from_a_skipped_group_fails(self):
        r, _ = self.run_({"unit": "", "windows-basic-coverage.info": self.REC}, [])
        self.assertEqual(r.returncode, 1)
        self.assertIn("windows did not run", r.stdout)

    def test_a_path_that_is_not_repository_relative_fails(self):
        # Each producing job rewrites its own paths (relativize_lcov.py); one
        # that did not must fail here, named.
        for path in ["D:\\a\\oidc\\oidc\\packages\\oidc\\lib\\oidc.dart",
                     "/Users/runner/work/oidc/oidc/packages/oidc/lib/oidc.dart",
                     "/home/runner/work/oidc/oidc/packages/oidc/lib/oidc.dart",
                     "/packages/oidc/lib/oidc.dart", "../../oidc_core/lib/a.dart",
                     "packages\\oidc\\lib\\oidc.dart"]:
            with self.subTest(path=path):
                r, _ = self.run_({"unit": "", "web-coverage.info": f"SF:{path}\nend_of_record\n"}, ["web"])
                self.assertEqual(r.returncode, 1)
                self.assertIn(f"web: web-coverage.info: SF:{path} is not repository-relative", r.stdout)

    def test_web_adds_no_lines_to_a_file_another_report_has(self):
        # Patrol's web report also counts doc comments and signatures.
        shared = "SF:packages/oidc_core/lib/a.dart\n"
        only = "SF:packages/oidc_web/lib/b.dart\nDA:1,0\nDA:2,1\nLF:2\nLH:1\nend_of_record\n"
        r, w = self.run_({"unit": shared + "DA:2,0\nDA:3,1\nBRDA:8,0,0,1\nBRDA:9,0,0,1\nend_of_record\n",
                          "web-coverage.info": shared + "DA:1,0\nDA:2,5\nDA:4,7\nDA:8,0\nDA:9,2\nBRDA:2,0,0,0\nBRDA:6,0,0,0\nBRF:2\nBRH:0\nLF:4\nLH:3\nend_of_record\n"
                          + only}, ["web"])
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(w["web.info"], shared + "DA:2,5\nDA:9,2\nLF:2\nLH:2\nend_of_record\n" + only)
        summary = json.loads(r.stdout[:r.stdout.rindex("}") + 1])
        self.assertEqual(summary["web_only"], ["packages/oidc_web/lib/b.dart"])
        self.assertIn("packages/oidc_web/lib/b.dart", self.step_summary)

    def test_web_that_ran_without_coverage_fails(self):
        r, _ = self.run_({"unit": self.REC}, ["web"])
        self.assertEqual(r.returncode, 1)
        self.assertIn("web ran, but there is no web-*coverage.info", r.stdout)

    def test_bad_groups_fail(self):
        with tempfile.TemporaryDirectory() as d:
            for groups in ["", "{}", json.dumps({"android": "yes"})]:
                with self.subTest(groups=groups):
                    r = subprocess.run([sys.executable, self.SCRIPT, d, os.path.join(d, "u"), d],
                                       env=dict(os.environ, E2E_GROUPS=groups), capture_output=True, text=True)
                    self.assertEqual(r.returncode, 1)


class HelpersTest(unittest.TestCase):
    def test_dart_refs_reads_directives_and_configured_imports(self):
        refs, uris = job_select.dart_refs(
            "import 'a.dart';\nexport \"b.dart\" show x;\npart 'c.dart';\npart of 'lib.dart';\n"
            "import 'd.dart' if (dart.library.io) 'e.dart' if (dart.library.js_interop) 'package:p/f.dart';\n"
            "// import 'package:q/q.dart';\n")
        # The commented-out import counts too: that can only select more.
        self.assertEqual(sorted(uris), ["a.dart", "b.dart", "c.dart", "d.dart", "e.dart",
                                        "package:p/f.dart", "package:q/q.dart"])
        self.assertEqual(refs, {"p", "q"})

    def test_helper_patterns_match_names_and_directories_only(self):
        pats = job_select.helper_patterns("tool/ci/dart_tokens/bin/same_tokens.dart")
        hit = lambda t: any(p.search(t) for p in pats)  # noqa: E731
        for text in ["dart run bin/same_tokens.dart", "cd tool/ci/dart_tokens && x", "tool/ci/dart_tokens/*",
                     "working-directory: tool/ci/dart_tokens\n", '"dart_tokens"']:
            with self.subTest(text=text):
                self.assertTrue(hit(text))
        for text in ["tool/ci/dart_tokens_other", "not_same_tokens.dart", "tool/ci/x.py"]:
            with self.subTest(text=text):
                self.assertFalse(hit(text))


if __name__ == "__main__":
    unittest.main()
