#!/usr/bin/env bash
# Decide whether a pull request can affect the macOS / iOS e2e jobs.
#
# Usage: apple-e2e-changed.sh <base-sha> <head-sha>
#        apple-e2e-changed.sh --stdin   (NUL-separated file list on stdin, for
#                                        testing)
# Prints "true" or "false" on stdout; details go to stderr.
#
# Conservative by design: a changed file triggers the Apple jobs when it
# matches a trigger pattern and no ignore pattern. If the diff cannot be
# computed the answer is "true".
#
# Not triggers: oidc_android, oidc_linux, oidc_windows, oidc_web and
# oidc_web_core. Their Dart code never compiles into an iOS or macOS app, and a
# change to any pubspec.yaml still triggers.
set -uo pipefail

base="${1:-}"
head="${2:-}"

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
    # Dependency, tooling and CI configuration. tool/ci holds scripts the
    # Apple jobs run (scrub_artifacts.py, plist_has_keys.py) and the
    # self-hosted Mac's runner hooks.
    pubspec.yaml | */pubspec.yaml | pubspec.lock | */pubspec.lock) return 0 ;;
    melos.yaml | */melos.yaml | pubspec_overrides.yaml | */pubspec_overrides.yaml) return 0 ;;
    */Package.swift | */*.podspec) return 0 ;;
    .github/*) return 0 ;;
    tool/ci/*) return 0 ;;
  esac
  return 1
}

# Reads a NUL-separated file list on stdin and prints the answer. git quotes
# a path that contains `"`, a backslash or a control character unless -z is
# used, and a quoted path would match no pattern, so the list is never
# newline-separated text.
decide() {
  local result=false f
  while IFS= read -r -d '' f; do
    [[ -z "$f" ]] && continue
    if is_ignored "$f"; then
      echo "ignored: $f" >&2
    elif is_trigger "$f"; then
      echo "trigger: $f" >&2
      result=true
    else
      echo "other:   $f" >&2
    fi
  done
  echo "$result"
}

if [[ "$base" == "--stdin" ]]; then
  decide
  exit 0
fi

if [[ -z "$base" || -z "$head" ]]; then
  echo "missing base/head, running Apple jobs" >&2
  echo true
  exit 0
fi

# A NUL can't live in a bash variable, so the list goes through a file.
# --no-renames lists both sides of a rename, so a file moved out of a trigger
# path still triggers.
list=$(mktemp) || { echo "mktemp failed, running Apple jobs" >&2; echo true; exit 0; }
trap 'rm -f "$list"' EXIT
if ! git diff -z --no-renames --name-only "$base...$head" > "$list" 2>/dev/null; then
  echo "git diff failed, running Apple jobs" >&2
  echo true
  exit 0
fi
decide < "$list"
