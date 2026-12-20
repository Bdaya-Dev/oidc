#!/usr/bin/env bash
# Create a GitHub Release for the CURRENT version of every package under packages/.
#
# usage: tool/backfill_github_releases.sh [--dry-run]
#
# Skips packages with `publish_to: none` and packages whose current-version tag does not exist.
# Existing releases are skipped (see create_github_release.sh). Run with --dry-run first.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
flag=()
if [ "${1:-}" = "--dry-run" ]; then flag=(--dry-run); fi

count=0
for dir in "$root"/packages/*/; do
  pubspec="$dir/pubspec.yaml"
  [ -f "$pubspec" ] || continue
  if grep -Eq "^publish_to:[[:space:]]*['\"]?none['\"]?" "$pubspec"; then continue; fi
  pkg=$(basename "$dir")
  version=$(sed -n 's/^version:[[:space:]]*\([^[:space:]#]*\).*/\1/p' "$pubspec" | head -n1)
  [ -n "$version" ] || continue
  tag="$pkg-v$version"
  if ! git -C "$root" rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
    echo "skip: tag $tag does not exist" >&2
    continue
  fi
  "$root/tool/create_github_release.sh" "${flag[@]}" "$tag"
  count=$((count + 1))
done
echo "Processed $count release(s)." >&2
