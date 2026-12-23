#!/usr/bin/env bash
# The ci-gate job's checks, kept here so tool/ci/test_ci_gate.py can test
# them.
#
#   ci_gate.sh results
#       stdin: the gate job's `toJSON(needs)`. Exits 0 when every needed job
#       ended `success` or `skipped`, 1 when any ended otherwise (failure,
#       cancelled, or anything unexpected) or the input is not a non-empty
#       needs object.
#
#   ci_gate.sh coverage <gate-job>
#       stdin: the workflow's `jobs` map as JSON (yq -o=json '.jobs').
#       Exits 0 when <gate-job> runs `if: always()` and needs every other
#       job in the file, 1 otherwise. A job missing from `needs` would
#       never reach the gate, so its failure could not block a merge.
set -uo pipefail

results() {
  local json bad
  json=$(cat) || exit 1
  if ! jq -e 'type == "object" and length > 0
      and all(.[]; type == "object" and (.result | type) == "string")' \
      >/dev/null 2>&1 <<<"$json"; then
    echo "::error::ci-gate: expected toJSON(needs), a non-empty object of jobs that each have a result"
    exit 1
  fi
  jq -r 'to_entries[] | "\(.key): \(.value.result)"' <<<"$json" || exit 1
  bad=$(jq -r 'to_entries[]
      | select(.value.result != "success" and .value.result != "skipped")
      | "\(.key) ended \(.value.result)"' <<<"$json") || exit 1
  if [ -n "$bad" ]; then
    while IFS= read -r line; do
      echo "::error::ci-gate: $line"
    done <<<"$bad"
    exit 1
  fi
  echo "ci-gate: every needed job succeeded or was skipped"
}

coverage() {
  local gate="$1" json report
  json=$(cat) || exit 1
  if ! jq -e --arg g "$gate" 'type == "object" and has($g)' >/dev/null 2>&1 <<<"$json"; then
    echo "::error::ci-gate: expected the workflow's jobs map with a '$gate' job"
    exit 1
  fi
  # `needs` may be a single job id or a list.
  report=$(jq -r --arg g "$gate" '
      (.[$g].needs // [] | if type == "string" then [.] else . end) as $needs
      | ((keys - [$g]) - $needs | map("missing from needs: " + .)[]),
        (if (.[$g].if // "" | tostring | gsub("[${} ]"; "")) == "always()" then empty
         else "if: must be always(), is " + ((.[$g].if // "unset") | tostring) end)
    ' <<<"$json") || exit 1
  if [ -n "$report" ]; then
    while IFS= read -r line; do
      echo "::error::ci-gate ($gate): $line"
    done <<<"$report"
    exit 1
  fi
  echo "ci-gate ($gate): runs always() and needs all $(jq 'length - 1' <<<"$json") other jobs"
}

case "${1:-}" in
  results) results ;;
  coverage)
    [ -n "${2:-}" ] || { echo "usage: ci_gate.sh coverage <gate-job>" >&2; exit 2; }
    coverage "$2"
    ;;
  *)
    echo "usage: ci_gate.sh results | coverage <gate-job>" >&2
    exit 2
    ;;
esac
