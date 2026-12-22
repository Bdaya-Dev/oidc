#!/usr/bin/env bash
# Decide whether a pull request can affect the macOS / iOS e2e jobs.
#
# Usage: apple-e2e-changed.sh <base-sha> <head-sha>
#        apple-e2e-changed.sh --stdin   (file list on stdin, for testing)
# Prints "true" or "false" on stdout; details go to stderr.
#
# Conservative by design: a changed file triggers the Apple jobs when it
# matches a trigger pattern and no ignore pattern. If the diff cannot be
# computed the answer is "true".
set -uo pipefail

base="${1:-}"
head="${2:-}"

if [[ "$base" == "--stdin" ]]; then
  # Test mode: read the changed-file list from stdin.
  files=$(cat)
elif [[ -z "$base" || -z "$head" ]]; then
  echo "missing base/head, running Apple jobs" >&2
  echo true
  exit 0
fi

# --no-renames lists both sides of a rename, so a file moved out of a trigger
# path still triggers. core.quotePath=false keeps non-ASCII paths unescaped.
if [[ "$base" != "--stdin" ]] && ! files=$(git -c core.quotePath=false diff --no-renames --name-only "$base...$head" 2>/dev/null); then
  echo "git diff failed, running Apple jobs" >&2
  echo true
  exit 0
fi

# Never triggers, even when it sits under a trigger path.
is_ignored() {
  case "$1" in
    *.md | *.mdx) return 0 ;;
  esac
  return 1
}

# Can reach a macOS or iOS run.
is_trigger() {
  case "$1" in
    packages/oidc_darwin/*) return 0 ;;
    packages/oidc_core/*) return 0 ;;
    packages/oidc/*) return 0 ;;
    packages/oidc_platform_interface/*) return 0 ;;
    packages/oidc_default_store/*) return 0 ;;
    packages/oidc_loopback_listener/*) return 0 ;;
    # Transitive dependencies of oidc_core / the example app.
    packages/oidc_desktop/*) return 0 ;;
    packages/jose_plus/*) return 0 ;;
    packages/crypto_keys_plus/*) return 0 ;;
    packages/x509_plus/*) return 0 ;;
    packages/pointycastle_plus/*) return 0 ;;
    # Dependency, tooling and CI configuration.
    pubspec.yaml | */pubspec.yaml | pubspec.lock | */pubspec.lock) return 0 ;;
    melos.yaml | */melos.yaml | pubspec_overrides.yaml | */pubspec_overrides.yaml) return 0 ;;
    */Package.swift | */*.podspec) return 0 ;;
    .github/*) return 0 ;;
  esac
  return 1
}

result=false
while IFS= read -r f; do
  [[ -z "$f" ]] && continue
  if is_ignored "$f"; then
    echo "ignored: $f" >&2
  elif is_trigger "$f"; then
    echo "trigger: $f" >&2
    result=true
  else
    echo "other:   $f" >&2
  fi
done <<< "$files"

echo "$result"
