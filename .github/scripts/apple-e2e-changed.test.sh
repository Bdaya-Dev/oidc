#!/usr/bin/env bash
# Tests for apple-e2e-changed.sh. Run from anywhere.
set -uo pipefail
script="$(cd "$(dirname "$0")" && pwd)/apple-e2e-changed.sh"
fail=0

check() { # name expected files...
  local name="$1" expected="$2"; shift 2
  local got
  if [[ $# -eq 0 ]]; then
    got=$("$script" --stdin < /dev/null 2>/dev/null)
  else
    got=$(printf '%s\0' "$@" | "$script" --stdin 2>/dev/null)
  fi
  if [[ "$got" != "$expected" ]]; then
    echo "FAIL $name: expected $expected, got $got"; fail=1
  else
    echo "ok   $name"
  fi
}

check docs-only false README.md packages/oidc/CHANGELOG.md docs/guide.md
check web-only false packages/oidc_web/lib/src/a.dart packages/oidc_web_core/lib/b.dart
check android-only false packages/oidc_android/android/src/a.kt
check darwin true packages/oidc_darwin/darwin/oidc_darwin/Sources/a.swift
check core true packages/oidc_core/lib/src/a.dart
check oidc true packages/oidc/lib/oidc.dart
check example true packages/oidc/example/integration_test/a_test.dart
check example-patrol true packages/oidc/example/patrol_test/a_test.dart
check platform-interface true packages/oidc_platform_interface/lib/a.dart
check default-store true packages/oidc_default_store/lib/a.dart
check loopback true packages/oidc_loopback_listener/lib/a.dart
check desktop true packages/oidc_desktop/lib/a.dart
check jose true packages/jose_plus/lib/a.dart
check pubspec true packages/oidc_web/pubspec.yaml
check lock true pubspec.lock
check melos true melos.yaml
check workflow true .github/workflows/tests.yaml
check script true .github/scripts/apple-e2e-changed.sh
check tool-ci true tool/ci/scrub_artifacts.py
check tool-ci-mac-hooks true tool/ci/self_hosted_mac/lib.sh
check mixed true packages/oidc_web/lib/a.dart packages/oidc_core/lib/b.dart
check non-ascii true "packages/oidc_darwin/darwin/ü/a.swift"
check quote true 'packages/oidc_darwin/darwin/a"b.swift'
check backslash true 'packages/oidc_darwin/darwin/a\b.swift'
check tab true "$(printf 'packages/oidc_darwin/darwin/a\tb.swift')"
check newline true "$(printf 'packages/oidc_darwin/darwin/a\nb.swift')"
check unrelated false tool/other.txt
check empty false

# Real git diffs: renames and deletes must expose the old path, and names
# that git quotes without -z must still match. Paths with `"`, `\` or a tab
# are added through the index, so no file with such a name is ever written.
tmp=$(mktemp -d) || { echo "FAIL mktemp"; exit 1; }
trap 'rm -rf "$tmp"' EXIT
(
  cd "$tmp" && git init -q . && git config user.email t@t && git config user.name t
  mkdir -p packages/oidc_darwin/darwin packages/oidc_web/lib
  echo a > packages/oidc_darwin/darwin/a.swift
  echo b > "packages/oidc_darwin/darwin/ü.swift"
  echo c > packages/oidc_web/lib/c.dart
  git add -A && git commit -q -m base && git tag base
  git mv packages/oidc_darwin/darwin/a.swift packages/oidc_web/lib/a.swift
  git commit -q -am rename && git tag rename
  git rm -q "packages/oidc_darwin/darwin/ü.swift" && git commit -q -m delete && git tag delete
  mkdir -p packages/oidc_core/lib/src
  echo d > "packages/oidc_core/lib/src/ü.dart"
  git add -A && git commit -q -m add-nonascii-core && git tag nonascii
  blob=$(echo e | git hash-object -w --stdin)
  git update-index --add --cacheinfo "100644,$blob,packages/oidc_darwin/darwin/q\"uote.swift" &&
    git update-index --add --cacheinfo "100644,$blob,packages/oidc_darwin/darwin/back\slash.swift" &&
    git update-index --add --cacheinfo "100644,$blob,$(printf 'packages/oidc_darwin/darwin/t\tab.swift')" &&
    git commit -q -m add-quoted-names && git tag quoted
) >/dev/null 2>&1
run() { (cd "$tmp" && "$script" "$1" "$2" 2>/dev/null); }
expect_true() { # name base head
  if [[ "$(run "$2" "$3")" == true ]]; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi
}
expect_true "rename out of darwin" base rename
expect_true "delete non-ASCII darwin file" rename delete
expect_true "non-ASCII file under oidc_core" delete nonascii
if git -C "$tmp" rev-parse -q --verify quoted >/dev/null; then
  # Without -z, git prints these three names quoted, and none would match.
  expect_true "quote, backslash and tab names under darwin" nonascii quoted
  quoted=$(git -C "$tmp" diff --name-only nonascii...quoted | grep -c '^"')
  if [[ "$quoted" == 3 ]]; then
    echo "ok   git quotes those names without -z"
  else
    echo "FAIL git quoted $quoted of 3 names; the case above proves nothing"; fail=1
  fi
else
  case "$(uname -s)" in
    MINGW* | MSYS* | CYGWIN*)
      # Git for Windows refuses these paths (core.protectNTFS). CI runs this
      # on Linux, where the case is never skipped.
      echo "skip quote, backslash and tab names: git refuses them on Windows" ;;
    *) echo "FAIL could not commit the quote, backslash and tab names"; fail=1 ;;
  esac
fi
expect_true "missing SHAs run jobs" "" ""

exit $fail
