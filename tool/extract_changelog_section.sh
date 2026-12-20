#!/usr/bin/env bash
# Print the body of one version's section from a melos-generated CHANGELOG.md.
#
# usage: tool/extract_changelog_section.sh <CHANGELOG.md> <version>
#
# melos writes `## <version>` headings (older entries may be `## [<version>](url) (date)`).
# Prints the lines between that heading and the next `## ` heading, with leading and trailing
# blank lines trimmed. Exit 0 with the body on success; exit 1 (no output) if the file or the
# section is missing or empty.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <CHANGELOG.md> <version>" >&2
  exit 2
fi
file=$1
version=$2
[ -f "$file" ] || exit 1

body=$(
  awk -v want="$version" '
    { sub(/\r$/, "") }
    /^## / {
      if (found) exit
      h = substr($0, 4)
      sub(/^\[/, "", h)         # "[1.2.3](url) (date)" -> "1.2.3](url) (date)"
      sub(/[] ( \t].*$/, "", h) # keep only the first token
      if (h == want) found = 1
      next
    }
    found { print }
  ' "$file"
)
# Trim leading and trailing blank lines.
body=$(printf '%s\n' "$body" | sed -e '/./,$!d')
body=$(printf '%s' "$body" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')
[ -n "${body//[[:space:]]/}" ] || exit 1
printf '%s\n' "$body"
