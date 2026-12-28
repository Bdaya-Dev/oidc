#!/usr/bin/env bash
# The ci-gate job's checks, kept here so tool/ci/test_ci_gate.py can test
# them.
#
#   ci_gate.sh results <policy.json> <event>
#       stdin: the gate job's `toJSON(needs)`. <event>: github.event_name.
#       Exits 0 when the run may merge, 1 otherwise. On pull_request it may
#       read this run attempt's job records with `gh api` (GH_TOKEN,
#       GITHUB_REPOSITORY, GITHUB_RUN_ID, GITHUB_RUN_ATTEMPT): see "no_machine".
#
#   ci_gate.sh coverage <policy.json> <gate-job>
#       stdin: the workflow's `jobs` map as JSON (yq -o=json '.jobs').
#       Exits 0 when <gate-job> runs `if: always()` and needs every other
#       job, the policy names only real jobs and exactly the outputs of the
#       `changes` job, and each job in a group may skip on exactly its
#       group's output; 1 otherwise. A job missing from `needs` would never
#       reach the gate.
#
# The policy (tool/ci/ci_gate_policy.json) is:
#   {"outputs": ["code", ...],
#    "data_outputs": ["selection", ...],          (optional)
#    "skip_when_false": {"*": ["code"], "<job>": ["<output>", ...], ...},
#    "groups": {"<output>": ["<job>", ...], ...},  (optional)
#    "no_group": ["<job>", ...],                   (optional, job_select.py)
#    "no_machine": {"jobs": ["<job>", ...], "skips": ["<job>", ...]},  (optional)
#    "allowed_skips": {"<event>": ["<job>", ...], ...}}
# "data_outputs" are `changes` outputs that carry data rather than an answer
# (the job selection's JSON); they are not checked for "true"/"false".
# "groups" are tool/ci/job_select.py's E2E job groups.
# `changes` must succeed and answer each of "outputs" with exactly "true" or
# "false". Every other job must succeed, except that it may be skipped when
#   - one of the outputs listed for it, or for "*", is "false" (the change
#     cannot affect it), or
#   - it is listed in allowed_skips for this event (it skips by design).
# A skip under any other condition fails the gate. GitHub reports a skipped
# job as passing, so a typo in a job's `if:` or a dropped `needs: changes`
# would otherwise merge a code change with that job never run.
#
# One more case, on `pull_request` only: a job in "no_machine".jobs that ended
# `cancelled` or `abandoned` is a warning, not a failure, when every one of its
# job records that did not succeed or skip shows that GitHub never gave it a
# hosted runner: concluded `cancelled`, no runner, no steps, and no failure
# annotation but GitHub's "not acquired" one. The merge queue runs those jobs
# again before anything reaches main. A "no_machine".skips job may then be
# skipped too, because it needs them. A record that cannot be read proves
# nothing.
set -uo pipefail

fail() {
  echo "::error::ci-gate: $1"
  exit 1
}

# jq definitions shared by both modes.
defs='
  def strings: type == "array" and all(.[]; type == "string");
  def valid_policy:
    type == "object"
    and (.outputs | strings) and (.outputs | length > 0)
    and (.skip_when_false | type == "object")
    and all(.skip_when_false[]; strings)
    and (.allowed_skips | type == "object")
    and all(.allowed_skips[]; strings)
    and ((.data_outputs // []) | strings)
    and ((.no_group // []) | strings)
    and ((.groups // {}) | type == "object")
    and all((.groups // {})[]; strings)
    and ((.no_machine // {}) | type == "object"
         and ((.jobs // []) | strings) and ((.skips // []) | strings));
  def gates($p; $job): ($p.skip_when_false["*"] // []) + ($p.skip_when_false[$job] // []);
'

load_policy() {
  local file="$1"
  policy=$(cat -- "$file" 2>/dev/null) || fail "cannot read policy $file"
  jq -e "$defs valid_policy" >/dev/null 2>&1 <<<"$policy" ||
    fail "$file is not a valid policy"
}

# GitHub's annotation on a job that no hosted runner took.
NOT_ACQUIRED='The job was not acquired by Runner of type hosted even after multiple attempts'

# Prints the needs ids, as a JSON array, of the "no_machine" jobs that are
# proven never to have had a runner; warnings and the reasons for no proof go
# to stderr.
never_ran() {
  local json="$1" candidates job records unfinished ids id name notes proven=()
  candidates=$(jq -r --argjson p "$policy" '. as $n | ($p.no_machine.jobs // [])[]
      | select($n[.].result | IN("cancelled", "abandoned"))' <<<"$json" | tr -d '\r')
  if [ -z "$candidates" ]; then
    echo '[]'
    return
  fi
  if ! records=$(gh api --paginate "repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID/attempts/$GITHUB_RUN_ATTEMPT/jobs?per_page=100" |
    jq -es '[.[].jobs[]]'); then
    echo "::warning::ci-gate: could not read this run's jobs" >&2
    echo '[]'
    return
  fi
  for job in $candidates; do
    # The job's own record, its matrix legs ("ios (light)") and the jobs of
    # the workflow it calls ("macos / macos").
    unfinished=$(jq -c --arg j "$job" '[.[]
        | select(.name == $j or (.name | startswith($j + " (") or startswith($j + " / ")))
        | select(.conclusion | IN("success", "skipped") | not)]' <<<"$records") || continue
    jq -e 'length > 0 and all(.[];
        .status == "completed" and .conclusion == "cancelled"
        and (.runner_name // "") == "" and (.runner_id // 0) == 0
        and .steps == [])' >/dev/null <<<"$unfinished" || continue
    ids=$(jq -r '.[] | "\(.id) \(.name)"' <<<"$unfinished" | tr -d '\r')
    local names=() ok=true
    while read -r id name; do
      if notes=$(gh api "repos/$GITHUB_REPOSITORY/check-runs/$id/annotations" </dev/null) &&
        jq -e --arg m "$NOT_ACQUIRED" 'type == "array"
            and ([.[] | select(.annotation_level == "failure") | .message]
                 | length > 0 and all(. == $m))' >/dev/null 2>&1 <<<"$notes"; then
        names+=("$name")
      else
        ok=false
      fi
    done <<<"$ids"
    [ "$ok" = true ] || continue
    proven+=("$job")
    for name in "${names[@]}"; do
      echo "::warning::ci-gate: $name got no hosted runner and did not run; the merge queue runs it before anything reaches main" >&2
    done
  done
  jq -nc '$ARGS.positional' --args "${proven[@]+"${proven[@]}"}"
}

results() {
  local event="$2" json report policy no_machine='[]'
  load_policy "$1"
  json=$(cat) || exit 1
  jq -e 'type == "object" and length > 0
      and all(.[]; type == "object" and (.result | type) == "string")' \
    >/dev/null 2>&1 <<<"$json" ||
    fail "expected toJSON(needs), a non-empty object of jobs that each have a result"

  jq -r 'to_entries[] | "\(.key): \(.value.result)"' <<<"$json" || exit 1
  if [ "$event" = pull_request ]; then
    no_machine=$(never_ran "$json") || no_machine='[]'
  fi
  report=$(jq -r --arg event "$event" --argjson p "$policy" \
    --argjson nm "$no_machine" "$defs"'
      .changes as $c
      | if ($c | type) != "object" then "changes is not in needs"
        elif $c.result != "success" then "changes ended \($c.result)"
        else
          ($c.outputs // {}) as $o
          | [$p.outputs[] | select(($o[.] | IN("true", "false")) | not)] as $bad
          | if ($bad | length) > 0 then
              $bad[] | "changes answered \(.)=\($o[.] | tojson), not \"true\" or \"false\""
            else
              ($p.allowed_skips[$event] // []) as $allowed
              | to_entries[] | select(.key != "changes")
              | .key as $job | .value.result as $r
              | gates($p; $job) as $gates
              | if $r == "success" then empty
                elif ($nm | index($job)) != null then empty
                elif $r == "skipped" and ($nm | length) > 0
                    and ($p.no_machine.skips // [] | index($job)) != null then empty
                elif $r == "skipped" and any($gates[]; $o[.] == "false") then empty
                elif $r == "skipped" and ($allowed | index($job)) != null then empty
                elif $r == "skipped" then
                  "\($job) was skipped although "
                  + ([$gates[] | "\(.)=\($o[.])"] | join(", "))
                  + " and it is not an allowed skip on \($event)"
                else "\($job) ended \($r)"
                end
            end
        end' <<<"$json") || fail "could not evaluate the needs payload"
  if [ -n "$report" ]; then
    while IFS= read -r line; do
      echo "::error::ci-gate: $line"
    done <<<"$report"
    exit 1
  fi
  if [ "$no_machine" != '[]' ]; then
    echo "ci-gate: passed without the jobs that got no hosted runner; every other job succeeded, or skipped where the policy allows it"
    return
  fi
  echo "ci-gate: every needed job succeeded, or skipped where the policy allows it"
}

coverage() {
  local gate="$2" json report policy
  load_policy "$1"
  json=$(cat) || exit 1
  jq -e --arg g "$gate" 'type == "object" and has($g) and has("changes")' \
    >/dev/null 2>&1 <<<"$json" ||
    fail "expected the workflow's jobs map with '$gate' and 'changes' jobs"
  # `needs` may be a single job id or a list.
  report=$(jq -r --arg g "$gate" --argjson p "$policy" '
      (.[$g].needs // [] | if type == "string" then [.] else . end) as $needs
      | (keys - [$g]) as $jobs
      | (($jobs - $needs)[] | "missing from needs: \(.)"),
        (if (.[$g].if // "" | tostring | gsub("[${} ]"; "")) == "always()" then empty
         else "if: must be always(), is \(.[$g].if // "unset" | tostring)" end),
        ((.changes.outputs // {} | keys) as $have
         | ($p.outputs + ($p.data_outputs // []) | sort) as $want
         | if $want == $have then empty
           else "policy outputs \($want) differ from the changes outputs \($have)" end),
        (($p.groups // {}) | to_entries[]
         | .key as $g
         | (if IN($p.outputs[]; $g) then empty else "policy group \($g) is not an output" end),
           (.value[] | . as $j
            | if IN($jobs[]; $j) | not then "policy group \($g) names unknown job \($j)"
              elif ($p.skip_when_false[$j] // []) != [$g] then
                "\($j) is in group \($g), so skip_when_false must be [\"\($g)\"], is \($p.skip_when_false[$j] // [] | tojson)"
              else empty end)),
        ([($p.groups // {})[][]] | group_by(.)[] | select(length > 1)
         | "job \(.[0]) is in more than one group"),
        ([($p.skip_when_false | keys[] | select(. != "*")), $p.allowed_skips[][], ($p.no_group // [])[],
          ($p.no_machine // {} | (.jobs // [])[], (.skips // [])[])]
         | unique[] | select(IN($jobs[]) | not) | "policy names unknown job \(.)"),
        ([$p.skip_when_false[][]] | unique[] | select(IN($p.outputs[]) | not)
         | "policy skips on unknown output \(.)")
    ' <<<"$json") || fail "could not evaluate the workflow's jobs"
  if [ -n "$report" ]; then
    while IFS= read -r line; do
      echo "::error::ci-gate ($gate): $line"
    done <<<"$report"
    exit 1
  fi
  echo "ci-gate ($gate): runs always(), needs all $(jq 'length - 1' <<<"$json") other jobs, policy matches"
}

usage="usage: ci_gate.sh results <policy.json> <event> | coverage <policy.json> <gate-job>"
case "${1:-}" in
  results | coverage)
    [ -n "${2:-}" ] && [ -n "${3:-}" ] || { echo "$usage" >&2; exit 2; }
    "$1" "$2" "$3"
    ;;
  *)
    echo "$usage" >&2
    exit 2
    ;;
esac
