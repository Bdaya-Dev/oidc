#!/usr/bin/env bash
# Create a GitHub Release for one `<package>-v<version>` tag, using that version's CHANGELOG
# section as the notes. Idempotent: does nothing if the release already exists.
#
# usage: tool/create_github_release.sh [--dry-run] <tag>
#
# Needs `gh` (authenticated via GH_TOKEN) unless --dry-run, which only prints what it would do.
set -euo pipefail

dry_run=0
if [ "${1:-}" = "--dry-run" ]; then dry_run=1; shift; fi
tag=${1:?usage: $0 [--dry-run] <tag>}

root=$(cd "$(dirname "$0")/.." && pwd)
pkg=${tag%%-v[0-9]*}
version=${tag#"$pkg"-v}
if [ "$pkg" = "$tag" ] || [ -z "$version" ]; then
  echo "error: '$tag' is not <package>-v<version>" >&2
  exit 2
fi
changelog="$root/packages/$pkg/CHANGELOG.md"

if ! notes=$("$root/tool/extract_changelog_section.sh" "$changelog" "$version"); then
  notes="See the [CHANGELOG](https://github.com/Bdaya-Dev/oidc/blob/$tag/packages/$pkg/CHANGELOG.md) for details."
fi
# Same shape as bluefireteam/melos-action's create-release: notes, a rule, then the pub.dev link.
notes="$notes

---
Published to pub.dev: https://pub.dev/packages/$pkg/versions/$version"
title="$pkg v$version"

args=(--verify-tag --title "$title")
prerelease=no
latest=no
case "${version%%+*}" in *-*) args+=(--prerelease); prerelease=yes ;; esac
# Only the main package is "Latest"; every other tag must not take over the badge.
if [ "$tag" = oidc-v"$version" ]; then args+=(--latest); latest=yes; else args+=(--latest=false); latest=no; fi

if [ "$dry_run" = 1 ]; then
  echo "TAG: $tag"
  echo "TITLE: $title"
  echo "PRERELEASE: $prerelease"
  echo "LATEST: $latest"
  echo "NOTES (first ${DRY_RUN_NOTE_LINES:-6} lines):"
  printf '%s\n' "$notes" | head -n "${DRY_RUN_NOTE_LINES:-6}" | sed 's/^/    /'
  echo
  exit 0
fi

if gh release view "$tag" >/dev/null 2>&1; then
  echo "Release $tag already exists, skipping."
  exit 0
fi
notes_file=$(mktemp)
trap 'rm -f "$notes_file"' EXIT
printf '%s\n' "$notes" >"$notes_file"
gh release create "$tag" "${args[@]}" --notes-file "$notes_file"
