#!/usr/bin/env python3
"""Fails when the repository's stable Flutter version is not the same everywhere.

A job on a floating "stable" silently follows the newest release, and two pins
mean CI tests two different SDKs. The pin lives in one place:

  .github/actions/flutter_base/action.yaml   STABLE_FLUTTER_VERSION

Everything else must either carry the same x.y.z literal or pass an empty
version to flutter_base / integration_test_base, which resolve it.

Rules, applied to every .github/workflows/*.y{a,}ml and
.github/actions/*/action.y{a,}ml (comments ignored):

  1. STABLE_FLUTTER_VERSION is a plain x.y.z and appears once.
  2. Every `flutter-version:` value is "", the pin, or the resolver output
     `${{ steps.flutter_version.outputs.version }}` / `${{ inputs.flutter-version }}`.
     Any other literal (3.47.6, 3.50, 3.22.0 ...) fails.
  3. Every `uses: subosito/flutter-action` step has a non-empty `flutter-version:`
     (the pin or the resolver output).
  4. In flutter_base and integration_test_base the `flutter-version` input
     defaults to "".
  5. Every reusable-workflow input named `flutter_version` or `flutter-version`
     defaults to "" or the pin.
  6. flutter_base and integration_test_base contain no other x.y.z literal,
     except the version of a tool they `dart pub global activate`.
"""

from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
GITHUB = ROOT / ".github"
BASE = GITHUB / "actions" / "flutter_base" / "action.yaml"
RESOLVER_OUTPUTS = {
    "${{ steps.flutter_version.outputs.version }}",
    "${{ inputs.flutter-version }}",
}
XYZ = re.compile(r"^\d+\.\d+\.\d+$")

errors: list[str] = []


def err(path: pathlib.Path, line_no: int, message: str) -> None:
    rel = path.relative_to(ROOT).as_posix()
    errors.append(f"::error file={rel},line={line_no}::{message}")


def code_lines(path: pathlib.Path) -> list[tuple[int, str]]:
    """(line number, text) with full-line and trailing comments removed."""
    out = []
    for i, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        text = re.sub(r"(^|\s)#.*$", "", raw).rstrip()
        if text.strip():
            out.append((i, text))
    return out


def unquote(value: str) -> str:
    value = value.strip()
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
        value = value[1:-1]
    return value


def indent(text: str) -> int:
    return len(text) - len(text.lstrip(" "))


def files() -> list[pathlib.Path]:
    found: list[pathlib.Path] = []
    for pattern in ("workflows/*.yaml", "workflows/*.yml", "actions/*/action.yaml", "actions/*/action.yml"):
        found.extend(sorted(GITHUB.glob(pattern)))
    return found


# --- the pin ---------------------------------------------------------------
pin = ""
pin_hits = 0
if not BASE.exists():
    errors.append("::error::.github/actions/flutter_base/action.yaml is missing")
else:
    for n, text in code_lines(BASE):
        m = re.search(r"STABLE_FLUTTER_VERSION:\s*(.+)$", text)
        if m:
            pin_hits += 1
            value = unquote(m.group(1))
            if not XYZ.match(value):
                err(BASE, n, f"STABLE_FLUTTER_VERSION must be a plain x.y.z, got {value!r}")
            else:
                pin = value
    if pin_hits != 1:
        err(BASE, 1, f"expected exactly one STABLE_FLUTTER_VERSION, found {pin_hits}")
print(f"stable pin: {pin or '<none>'}")

# --- rules 2, 3, 5 over every file -------------------------------------------
for path in files():
    lines = code_lines(path)
    for idx, (n, text) in enumerate(lines):
        # rule 2
        m = re.match(r"\s*-?\s*flutter-version:\s*(.*)$", text)
        if m:
            value = unquote(m.group(1))
            if value and value not in RESOLVER_OUTPUTS and value != pin:
                err(path, n, f"flutter-version {value!r} is not the stable pin {pin!r}")
        # rule 3
        if re.search(r"uses:\s*subosito/flutter-action", text):
            step_indent = indent(text) - (2 if text.lstrip().startswith("- ") else 0)
            version = None
            for n2, t2 in lines[idx + 1:]:
                # the step ends at the next list item at (or left of) the step's indent
                if t2.lstrip().startswith("- ") and indent(t2) <= step_indent:
                    break
                if indent(t2) < step_indent:
                    break
                m2 = re.match(r"\s*flutter-version:\s*(.*)$", t2)
                if m2:
                    version = unquote(m2.group(1))
                    break
            # `with:` may also come before `uses:` in the same step
            if version is None:
                for n2, t2 in reversed(lines[:idx]):
                    if t2.lstrip().startswith("- ") and indent(t2) <= step_indent:
                        break
                    m2 = re.match(r"\s*flutter-version:\s*(.*)$", t2)
                    if m2:
                        version = unquote(m2.group(1))
                        break
            if not version:
                err(path, n, "subosito/flutter-action without a flutter-version")
        # rule 5: reusable-workflow inputs
        m = re.match(r"(\s*)(flutter_version|flutter-version):\s*$", text)
        if m and path.parent.name == "workflows":
            base = len(m.group(1))
            for n2, t2 in lines[idx + 1:]:
                if indent(t2) <= base:
                    break
                m2 = re.match(r"\s*default:\s*(.*)$", t2)
                if m2:
                    value = unquote(m2.group(1))
                    if value and value != pin:
                        err(path, n2, f"reusable workflow default {value!r} is not the stable pin {pin!r}")

# --- rule 4 --------------------------------------------------------------------
for name in ("flutter_base", "integration_test_base"):
    path = GITHUB / "actions" / name / "action.yaml"
    lines = code_lines(path)
    seen = False
    for idx, (n, text) in enumerate(lines):
        if re.match(r"\s{2}flutter-version:\s*$", text):
            for n2, t2 in lines[idx + 1:]:
                if indent(t2) <= 2:
                    break
                m2 = re.match(r"\s*default:\s*(.*)$", t2)
                if m2:
                    seen = True
                    if unquote(m2.group(1)) != "":
                        err(path, n2, f"the flutter-version input must default to \"\", got {m2.group(1)!r}")
    if not seen:
        err(path, 1, "no `flutter-version` input with a default found")

# --- rule 6: no other Flutter-looking x.y.z literal inside the resolver files ------
for name in ("flutter_base", "integration_test_base"):
    path = GITHUB / "actions" / name / "action.yaml"
    for n, text in code_lines(path):
        rest = re.sub(r"\bpub global activate \S+ \d+\.\d+\.\d+", "", text)
        for literal in re.findall(r"(?<![\w.@/-])\d+\.\d+\.\d+(?![\w.-])", rest):
            if literal != pin:
                err(path, n, f"literal {literal} in {name} is not the stable pin {pin!r}")

if errors:
    print("\n".join(errors))
    sys.exit(1)
print("ok")
