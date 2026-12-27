#!/usr/bin/env bash
# Decides whether a change can affect the end-to-end jobs in tests.yaml
# (android, ios, macos, linux, windows, web, darwin-coordinator,
# darwin-cocoapods). The `changes` job runs it and publishes the answer as
# its `e2e` output.
#
# Usage: e2e_changed.sh paths  <base> <head>   prints true, false or dart
#        e2e_changed.sh tokens <base> <head>   prints true or false
#
# <base> and <head> are commits; the diff is base..head, so a pull request
# passes its merge base. Each changed path counts as:
#   - docs, never a reason to run: *.md, or anything under docs/
#   - a modified .dart file: a reason to run only if its tokens differ with
#     comments left out. `paths` stops here and prints "dart", so the caller
#     can set up Dart; `tokens` compares them with tool/ci/dart_tokens.
#   - anything else, including an added or deleted .dart file: run.
# The answer is "true" (run) whenever it is unclear: a missing or all-zero
# revision, a failed diff or blob read, an empty diff, a .dart file that does
# not parse, or the comparison failing for any reason. SAME_TOKENS, when set,
# is the path of a command to compare with instead of the Dart tool (tests).
set -uo pipefail

mode="${1:-}"
base="${2:-}"
head="${3:-}"
here=$(cd "$(dirname "$0")" && pwd) || exit 1

run_e2e() {
  echo "$1: running the E2E jobs" >&2
  echo true
  exit 0
}

case "$mode" in
  paths | tokens) ;;
  *)
    echo "usage: e2e_changed.sh paths|tokens <base> <head>" >&2
    exit 2
    ;;
esac
for rev in "$base" "$head"; do
  case "$rev" in
    "" | *0000000000000000000000000000000000000000*)
      run_e2e "missing or all-zero revision '$rev'" ;;
  esac
done

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT

# -z: status and path come out as NUL-terminated fields, never quoted.
# --no-renames: a rename is a delete plus an add, so both paths count.
if ! git diff --name-status -z --no-renames "$base" "$head" -- >"$tmp/list"; then
  run_e2e "git diff failed"
fi
mapfile -d '' -t fields <"$tmp/list" || run_e2e "cannot read the diff"
[ "${#fields[@]}" -gt 0 ] || run_e2e "empty diff"
[ $(( ${#fields[@]} % 2 )) -eq 0 ] || run_e2e "diff has an odd number of fields"

dart_files=()
for ((i = 0; i < ${#fields[@]}; i += 2)); do
  status="${fields[i]}"
  path="${fields[i + 1]}"
  case "$path" in
    *.md | docs/*)
      echo "docs: $path" >&2
      continue
      ;;
  esac
  if [ "$status" = M ] && [[ "$path" == *.dart ]]; then
    echo "dart: $path" >&2
    dart_files+=("$path")
    continue
  fi
  run_e2e "$status $path"
done

if [ "${#dart_files[@]}" -eq 0 ]; then
  echo "only docs changed: skipping the E2E jobs" >&2
  echo false
  exit 0
fi
if [ "$mode" = paths ]; then
  echo "${#dart_files[@]} modified .dart file(s) to compare" >&2
  echo dart
  exit 0
fi

pairs=()
for i in "${!dart_files[@]}"; do
  path="${dart_files[i]}"
  git cat-file blob "$base:$path" >"$tmp/$i.before" || run_e2e "cannot read $path at $base"
  git cat-file blob "$head:$path" >"$tmp/$i.after" || run_e2e "cannot read $path at $head"
  echo "pair $i: $path" >&2
  pairs+=("$tmp/$i.before" "$tmp/$i.after")
done

if [ -n "${SAME_TOKENS:-}" ]; then
  "$SAME_TOKENS" "${pairs[@]}" >&2
else
  (cd "$here/dart_tokens" && dart run bin/same_tokens.dart "${pairs[@]}") >&2
fi
rc=$?
if [ "$rc" -ne 0 ]; then
  run_e2e "a .dart file changed beyond comments, or the comparison failed (exit $rc)"
fi
echo "only comments and whitespace changed in .dart files: skipping the E2E jobs" >&2
echo false
