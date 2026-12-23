#!/usr/bin/env bash
# Decides whether a change can affect what tests.yaml checks. The `changes`
# job runs it; its answer gates every test job.
#
# Usage: code_changed.sh <revision>...   passed to `git diff`, for example
#                                        BASE...HEAD (pull request) or
#                                        BEFORE AFTER (push)
#        code_changed.sh --stdin         NUL-separated paths on stdin (tests)
#
# Prints "true" or "false" on stdout. Each path and the reason for the answer
# go to stderr.
#
# "false" only when every changed path is Markdown (*.md), the rule the
# workflow-level `paths-ignore: ["**.md"]` applied before. When the answer
# is unclear (no revision, an all-zero SHA such as a new tag's `before`, a
# failed diff, an empty diff) it prints "true": running the tests is the
# safe default.
set -uo pipefail

list=$(mktemp) || exit 1
trap 'rm -f "$list"' EXIT

run_tests() {
  echo "$1: running the tests" >&2
  echo true
  exit 0
}

if [ "${1:-}" = "--stdin" ]; then
  cat >"$list" || exit 1
else
  [ "$#" -gt 0 ] || run_tests "no revision given"
  for rev in "$@"; do
    case "$rev" in
      "" | *0000000000000000000000000000000000000000*)
        run_tests "missing or all-zero revision '$rev'" ;;
    esac
  done
  # -z: paths come out verbatim and NUL-terminated. Without it git quotes
  # names that contain a tab, a newline, `"` or `\`, and a quoted name no
  # longer ends in .md. --no-renames lists both sides of a rename, so moving
  # a file to a .md name still counts the old path.
  if ! git diff --name-only -z --no-renames "$@" -- >"$list"; then
    run_tests "git diff failed"
  fi
fi

total=0
code=0
while IFS= read -r -d '' path || [ -n "$path" ]; do
  total=$((total + 1))
  case "$path" in
    *.md) echo "docs: $path" >&2 ;;
    *)
      echo "code: $path" >&2
      code=$((code + 1))
      ;;
  esac
done <"$list"

[ "$total" -gt 0 ] || run_tests "empty diff"
if [ "$code" -gt 0 ]; then
  echo "$code of $total changed path(s) are not Markdown" >&2
  echo true
else
  echo "all $total changed path(s) are Markdown: skipping the tests" >&2
  echo false
fi
