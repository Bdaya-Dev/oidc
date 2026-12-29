#!/usr/bin/env bash
# Deploy one Firebase Hosting preview channel with honest error classification.
#
# Why not FirebaseExtended/action-hosting-deploy: firebase-tools' apiv2 client
# retries POSTs after transient "premature close" network errors even though
# the channel-release POST is not idempotent. The first POST usually succeeds
# server-side, so the retry gets HTTP 400 FAILED_PRECONDITION ("supplied
# version ... is the current active version"). The action treats that as a
# hard failure and, when given a repoToken, writes a failing "Deploy Preview"
# check-run onto the PR even when the job is green.
#
# Every decision here reads firebase-tools' --json output, which goes to
# stdout as {"status": "success", "result": ...} or
# {"status": "error", "error": "<message>"}; its log lines go to stderr and are
# only echoed. When the deploy fails, the channel is read back with
# `hosting:channel:list --json`. If its current release is a FINALIZED version
# created after this script started, the content from this run is live, and the
# failure was the redundant retry above, so the deploy counts as a success.
# Anything else fails the step.
#
# Inputs (env): FIREBASE_SERVICE_ACCOUNT, PROJECT_ID, TARGET, CHANNEL
#               FIREBASE_CLI (optional) overrides the firebase-tools command;
#               the self-test uses it to substitute a stub.
# Outputs (GITHUB_OUTPUT): url=<stable channel URL>
set -euo pipefail

: "${FIREBASE_SERVICE_ACCOUNT:?}" "${PROJECT_ID:?}" "${TARGET:?}" "${CHANNEL:?}"

export GOOGLE_APPLICATION_CREDENTIALS="${RUNNER_TEMP}/firebase-sa-${TARGET}.json"
printf '%s' "$FIREBASE_SERVICE_ACCOUNT" > "$GOOGLE_APPLICATION_CREDENTIALS"
work="$(mktemp -d)"
trap 'rm -f "$GOOGLE_APPLICATION_CREDENTIALS"; rm -rf "$work"' EXIT

read -r -a FIREBASE <<<"${FIREBASE_CLI:-npx --yes firebase-tools@15}"

# Version createTime is server time; allow a few seconds of runner clock skew.
started_epoch=$(($(date -u +%s) - 5))

# Prints the value of a top-level "status" field, or "invalid" when the file is
# empty, is not JSON, or is not one JSON object with a string status.
json_status() {
  local s
  if [ ! -s "$1" ]; then
    echo invalid
  elif s="$(jq -r 'if type == "object" and (.status | type) == "string" then .status else "invalid" end' "$1" 2>/dev/null)"; then
    echo "$s"
  else
    echo invalid
  fi
}

deploy_code=0
"${FIREBASE[@]}" hosting:channel:deploy "$CHANNEL" \
  --only "$TARGET" --expires 7d --project "$PROJECT_ID" --json \
  >"$work/deploy.json" 2>"$work/deploy.log" || deploy_code=$?
cat "$work/deploy.log" >&2
cat "$work/deploy.json"
echo
deploy_status="$(json_status "$work/deploy.json")"
echo "firebase hosting:channel:deploy exit=${deploy_code} status=${deploy_status}"

url=""
if [ "$deploy_code" -eq 0 ] && [ "$deploy_status" = "success" ]; then
  url="$(jq -r --arg t "$TARGET" '.result[$t].url // ""' "$work/deploy.json")"
  if [ -z "$url" ]; then
    echo "::error title=Firebase preview deploy::target=${TARGET} channel=${CHANNEL}: the deploy reported success but its JSON result has no url for ${TARGET}"
    exit 1
  fi
elif [ "$deploy_code" -eq 0 ]; then
  echo "::error title=Firebase preview deploy::target=${TARGET} channel=${CHANNEL}: exit 0 but the --json output has status '${deploy_status}'"
  exit 1
else
  if [ "$deploy_status" = "error" ]; then
    echo "firebase reported: $(jq -r '.error // ""' "$work/deploy.json")"
    # No channel was created, so there is nothing to read back.
    if jq -e '.error | tostring | test("HTTP Error: 429,.*channel quota reached")' \
      "$work/deploy.json" >/dev/null; then
      echo "::error title=Firebase preview channel quota reached::${TARGET} has no room for channel ${CHANNEL}. Deleting channels of closed PRs frees up space; they also expire 7 days after their last deploy."
      exit 1
    fi
  fi
  list_code=0
  "${FIREBASE[@]}" hosting:channel:list --site "$TARGET" --project "$PROJECT_ID" --json \
    >"$work/list.json" 2>"$work/list.log" || list_code=$?
  cat "$work/list.log" >&2
  list_status="$(json_status "$work/list.json")"
  if [ "$list_code" -ne 0 ] || [ "$list_status" != "success" ]; then
    echo "::error title=Firebase preview deploy failed::target=${TARGET} channel=${CHANNEL}: deploy exit ${deploy_code}, and the channel could not be read back (exit ${list_code}, status ${list_status})"
    exit 1
  fi
  # The channel's current release, if it is a FINALIZED version this run
  # created; otherwise nothing.
  live="$(jq -c --arg c "$CHANNEL" --argjson since "$started_epoch" '
      [ .result.channels[]?
        | select(.name | endswith("/channels/" + $c))
        | select(.release.version.status == "FINALIZED")
        | select((.release.version.createTime // "")
                 | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601 >= $since)
        | {url, version: .release.version.name, created: .release.version.createTime} ]
      | first // empty' "$work/list.json")"
  if [ -z "$live" ]; then
    echo "::error title=Firebase preview deploy failed::target=${TARGET} channel=${CHANNEL}: deploy exit ${deploy_code}, and the channel's current release is not a version created by this run"
    exit 1
  fi
  url="$(jq -r '.url // ""' <<<"$live")"
  echo "::notice title=Redundant release::${TARGET}/${CHANNEL}: deploy exit ${deploy_code}, but the channel is serving $(jq -r .version <<<"$live"), created $(jq -r .created <<<"$live") by this run; treating as success."
  if [ -z "$url" ]; then
    echo "::error title=Firebase preview deploy::target=${TARGET} channel=${CHANNEL}: the channel has no url"
    exit 1
  fi
fi

echo "url=${url}" >> "$GITHUB_OUTPUT"
{
  echo "### Firebase preview: \`${TARGET}\`"
  echo "${url} (expires 7d after last deploy)"
} >> "$GITHUB_STEP_SUMMARY"
