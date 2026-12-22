#!/usr/bin/env bash
# Fails when the repository's stable Flutter version is not the same everywhere.
#
# The pin lives in .github/actions/flutter_base/action.yaml
# (STABLE_FLUTTER_VERSION); the workflows that call subosito/flutter-action
# directly repeat it as `flutter-version: "<version>"`. Every distinct version is
# a separate 1.7-2.2 GB entry in the 10 GB repository cache.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
pin="$(grep -oE 'STABLE_FLUTTER_VERSION: "[0-9.]+"' "$root/.github/actions/flutter_base/action.yaml" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
if [ -z "$pin" ]; then
  echo "::error::no STABLE_FLUTTER_VERSION found in flutter_base/action.yaml"
  exit 1
fi
echo "stable pin: $pin"

status=0
for f in pana.yaml deploy_firebase.yaml firebase_preview.yaml; do
  file="$root/.github/workflows/$f"
  count="$(grep -cE 'flutter-version: "[0-9.]+"' "$file" || true)"
  if [ "$count" -lt 2 ]; then
    echo "::error file=.github/workflows/$f::expected 2 pinned flutter-version entries, found $count"
    status=1
  fi
  while read -r v; do
    if [ "$v" != "$pin" ]; then
      echo "::error file=.github/workflows/$f::flutter-version $v differs from the stable pin $pin"
      status=1
    fi
  done < <(grep -oE 'flutter-version: "[0-9.]+"' "$file" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+')
done

# A stable-channel call that names no version would float and create its own SDK
# cache entry.
for f in "$root"/.github/workflows/*.yaml; do
  case "$(basename "$f")" in tests.yaml|dart_package.yaml|flutter_package.yaml) continue ;; esac
  if grep -q 'subosito/flutter-action' "$f" && ! grep -q 'flutter-version:' "$f"; then
    echo "::error file=.github/workflows/$(basename "$f")::calls subosito/flutter-action without flutter-version"
    status=1
  fi
done
exit "$status"
