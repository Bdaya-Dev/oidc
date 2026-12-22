#!/usr/bin/env bash
# Tests for apple-e2e-changed.sh. Run from anywhere.
set -uo pipefail
script="$(cd "$(dirname "$0")" && pwd)/apple-e2e-changed.sh"
fail=0

check() { # name expected files...
  local name="$1" expected="$2"; shift 2
  local got
  got=$(printf '%s\n' "$@" | "$script" --stdin 2>/dev/null)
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
check mixed true packages/oidc_web/lib/a.dart packages/oidc_core/lib/b.dart
check non-ascii true "packages/oidc_darwin/darwin/ü/a.swift"
check unrelated false tool/other.txt
check empty false

# Real git diffs: renames and deletes must expose the old path.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
(
  cd "$tmp" && git init -q . && git config user.email t@t && git config user.name t
  mkdir -p packages/oidc_darwin/darwin packages/oidc_web/lib
  echo a > packages/oidc_darwin/darwin/a.swift
  echo b > "packages/oidc_darwin/darwin/ü.swift"
  echo c > packages/oidc_web/lib/c.dart
  git add -A && git commit -q -m base
  git mv packages/oidc_darwin/darwin/a.swift packages/oidc_web/lib/a.swift
  git commit -q -am rename
  git rm -q "packages/oidc_darwin/darwin/ü.swift" && git commit -q -m delete
  mkdir -p packages/oidc_core/lib/src
  echo d > "packages/oidc_core/lib/src/ü.dart"
  git add -A && git commit -q -m add-nonascii-core
) >/dev/null 2>&1
base=$(git -C "$tmp" rev-list --max-parents=0 HEAD)
first=$(git -C "$tmp" rev-parse HEAD~2)
second=$(git -C "$tmp" rev-parse HEAD~1)
head=$(git -C "$tmp" rev-parse HEAD)
run() { (cd "$tmp" && "$script" "$1" "$2" 2>/dev/null); }
[[ "$(run "$base" "$first")" == true ]] && echo "ok   rename out of darwin" || { echo "FAIL rename out of darwin"; fail=1; }
[[ "$(run "$first" "$second")" == true ]] && echo "ok   delete non-ASCII darwin file" || { echo "FAIL delete non-ASCII"; fail=1; }
# Only core.quotePath=false makes this path match the oidc_core trigger.
[[ "$(run "$second" "$head")" == true ]] && echo "ok   non-ASCII file under oidc_core" || { echo "FAIL non-ASCII file under oidc_core"; fail=1; }
[[ "$(run "" "")" == true ]] && echo "ok   missing SHAs run jobs" || { echo "FAIL missing SHAs"; fail=1; }

exit $fail
