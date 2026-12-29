"""Proves check_flutter_pin.py is load-bearing (the #545 review found 6 of 11
regressions slipping through the first version).

Copies the workflow and action files into a temp tree, applies one regression
at a time and requires the guard to fail for each. The "benign" cases must keep
passing, so the guard is not simply failing on everything.

Run: python3 tool/ci/mutation_check_flutter_pin.py
"""

import pathlib
import shutil
import subprocess
import sys
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
DOT = "." + "github"  # the CI config directory


def replace(rel, old, new, count=1):
    def apply(tree):
        p = tree / DOT / rel
        s = p.read_text(encoding="utf-8")
        assert old in s, f"stale mutant: {old!r} not in {rel}"
        p.write_text(s.replace(old, new, count), encoding="utf-8", newline="")
    return apply


def add_file(rel, content):
    def apply(tree):
        p = tree / DOT / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(content, encoding="utf-8", newline="")
    return apply


STEP = "      - uses: subosito/flutter-action@v2\n"
NEW_WORKFLOW = (
    "name: x\non: push\njobs:\n  j:\n    runs-on: ubuntu-latest\n    steps:\n" + STEP
)

# (label, mutation) that the guard MUST reject
MUTANTS = [
    ("pana.yaml pin changed", replace("workflows/pana.yaml", 'flutter-version: "3.50.4"', 'flutter-version: "3.47.6"')),
    ("deploy_firebase.yaml pin removed", replace("workflows/deploy_firebase.yaml", '          flutter-version: "3.50.4"\n', "", 2)),
    ("firebase_preview.yaml pin changed", replace("workflows/firebase_preview.yaml", 'flutter-version: "3.50.4"', 'flutter-version: "3.50.3"')),
    ("both pana pins loosened to x.y", replace("workflows/pana.yaml", 'flutter-version: "3.50.4"', 'flutter-version: "3.50"', 2)),
    ("STABLE_FLUTTER_VERSION changed", replace("actions/flutter_base/action.yaml", 'STABLE_FLUTTER_VERSION: "3.50.4"', 'STABLE_FLUTTER_VERSION: "3.50.5"')),
    ("STABLE_FLUTTER_VERSION removed", replace("actions/flutter_base/action.yaml", 'STABLE_FLUTTER_VERSION: "3.50.4"', "STABLE_FLUTTER_VERSION_REMOVED: x")),
    ("STABLE_FLUTTER_VERSION not x.y.z", replace("actions/flutter_base/action.yaml", 'STABLE_FLUTTER_VERSION: "3.50.4"', 'STABLE_FLUTTER_VERSION: "3.50"')),
    ("resolver hardcodes another version", replace("actions/flutter_base/action.yaml", 'version="$STABLE_FLUTTER_VERSION"', 'version="3.47.6"')),
    ("flutter_base default set to 3.47.6", replace("actions/flutter_base/action.yaml", 'default: ""', 'default: "3.47.6"')),
    ("integration_test_base default set to 3.47.6", replace("actions/integration_test_base/action.yaml", 'default: ""', 'default: "3.47.6"')),
    ("integration_test_base default set to the pin", replace("actions/integration_test_base/action.yaml", 'default: ""', 'default: "3.50.4"')),
    ("tests.yaml call pins 3.47.6", replace("workflows/tests.yaml", 'flutter-version: ""', 'flutter-version: "3.47.6"')),
    ("tests.yaml call passes an unknown expression", replace("workflows/tests.yaml", 'flutter-version: ""', "flutter-version: ${{ matrix.flutter }}")),
    ("new .yaml pinned to 3.47.6", add_file("workflows/extra.yaml", NEW_WORKFLOW + '        with:\n          flutter-version: "3.47.6"\n')),
    ("new .yaml calling flutter-action without a version", add_file("workflows/extra.yaml", NEW_WORKFLOW + "        with:\n          channel: stable\n")),
    ("new .yaml calling flutter-action with no with:", add_file("workflows/extra.yaml", NEW_WORKFLOW)),
    ("new .yml calling flutter-action without a version", add_file("workflows/extra.yml", NEW_WORKFLOW + "        with:\n          channel: stable\n")),
    ("new .yml pinned to 3.47.6", add_file("workflows/extra.yml", NEW_WORKFLOW + '        with:\n          flutter-version: "3.47.6"\n')),
    ("release-tag.yml pin removed", replace("workflows/release-tag.yml", '          flutter-version: "3.50.4"\n', "")),
    ("release-publish.yml pin changed", replace("workflows/release-publish.yml", 'flutter-version: "3.50.4"', 'flutter-version: "3.47.6"')),
    ("release-prepare.yml loses its with: block", replace("workflows/release-prepare.yml", '        with:\n          channel: stable\n          flutter-version: "3.50.4"\n', "")),
    ("second flutter-action call in flutter_base loses its version", replace("actions/flutter_base/action.yaml", "        flutter-version: ${{ steps.flutter_version.outputs.version }}\n", "", 2)),
    ("reusable workflow default 3.22.0", add_file("workflows/reuse.yaml", "name: r\non:\n  workflow_call:\n    inputs:\n      flutter_version:\n        required: false\n        type: string\n        default: 3.22.0\njobs:\n  j:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo\n")),
    ("composite action pinned to 3.47.6", add_file("actions/other/action.yaml", 'name: o\nruns:\n  using: composite\n  steps:\n    - uses: subosito/flutter-action@v2\n      with:\n        flutter-version: "3.47.6"\n')),
]

# Changes the guard must tolerate
BENIGN = [
    ("a comment mentioning 3.47.6", replace("workflows/pana.yaml", "name: ", "# was 3.47.6\nname: ")),
    ("a trailing comment mentioning 3.47.6", replace("workflows/pana.yaml", 'flutter-version: "3.50.4"', 'flutter-version: "3.50.4"  # was 3.47.6', 1)),
    ("a new workflow without flutter", add_file("workflows/plain.yaml", "name: p\non: push\njobs:\n  j:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo hi\n")),
    ("a new .yml that pins the pin", add_file("workflows/pinned.yml", NEW_WORKFLOW + '        with:\n          flutter-version: "3.50.4"\n')),
]


def run_guard(tree):
    return subprocess.run(
        [sys.executable, str(tree / "tool" / "ci" / "check_flutter_pin.py")],
        capture_output=True, text=True,
    ).returncode


def fresh_tree(base):
    tree = pathlib.Path(tempfile.mkdtemp(dir=base))
    shutil.copytree(ROOT / DOT, tree / DOT, ignore=shutil.ignore_patterns("patches"))
    (tree / "tool" / "ci").mkdir(parents=True)
    shutil.copy(HERE / "check_flutter_pin.py", tree / "tool" / "ci" / "check_flutter_pin.py")
    return tree


def main():
    bad = 0
    with tempfile.TemporaryDirectory() as base:
        tree = fresh_tree(base)
        if run_guard(tree) != 0:
            print("the unmutated tree does not pass the guard; fix that first")
            return 2
        for label, mutate in MUTANTS:
            tree = fresh_tree(base)
            mutate(tree)
            if run_guard(tree) == 0:
                print(f"SURVIVED {label}")
                bad += 1
            else:
                print(f"killed   {label}")
        for label, mutate in BENIGN:
            tree = fresh_tree(base)
            mutate(tree)
            if run_guard(tree) != 0:
                print(f"FALSE ALARM {label}")
                bad += 1
            else:
                print(f"passes   {label}")
    if bad:
        print(f"{bad} problem(s)")
        return 1
    print(f"all {len(MUTANTS)} mutants killed, {len(BENIGN)} benign changes accepted")
    return 0


if __name__ == "__main__":
    sys.exit(main())
