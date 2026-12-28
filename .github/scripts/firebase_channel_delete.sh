#!/usr/bin/env bash
# Delete the two preview channels of a closed PR, pr-<n>-docs and
# pr-<n>-example, so they stop counting against the site's channel quota.
#
# Every decision reads firebase-tools' --json output (see
# firebase_channel_deploy.sh). When a delete fails, the site's channels are
# listed: a channel that is not there (never deployed, or expired) is a
# success. Anything else fails the step.
#
# Inputs (env): FIREBASE_SERVICE_ACCOUNT, PROJECT_ID, PR_NUMBER
#               FIREBASE_CLI (optional) overrides the firebase-tools command;
#               the self-test uses it to substitute a stub.
set -euo pipefail

: "${FIREBASE_SERVICE_ACCOUNT:?}" "${PROJECT_ID:?}" "${PR_NUMBER:?}"

# The channel names are built from this and nothing else, so `live` can never
# be named.
if [[ ! "$PR_NUMBER" =~ ^[1-9][0-9]*$ ]]; then
  echo "::error title=Firebase preview cleanup::PR_NUMBER is not a PR number: '${PR_NUMBER}'"
  exit 1
fi

export GOOGLE_APPLICATION_CREDENTIALS="${RUNNER_TEMP}/firebase-sa-delete.json"
printf '%s' "$FIREBASE_SERVICE_ACCOUNT" > "$GOOGLE_APPLICATION_CREDENTIALS"
work="$(mktemp -d)"
trap 'rm -f "$GOOGLE_APPLICATION_CREDENTIALS"; rm -rf "$work"' EXIT

read -r -a FIREBASE <<<"${FIREBASE_CLI:-npx --yes firebase-tools@15}"

# True when the file is one JSON object with "status": "success".
succeeded() {
  [ -s "$1" ] && jq -e '.status == "success"' "$1" >/dev/null 2>&1
}

failed=0
for kind in docs example; do
  site="oidc-flutter-${kind}"
  channel="pr-${PR_NUMBER}-${kind}"
  code=0
  "${FIREBASE[@]}" hosting:channel:delete "$channel" \
    --site "$site" --project "$PROJECT_ID" --force --json \
    >"$work/delete.json" 2>"$work/delete.log" || code=$?
  cat "$work/delete.log" >&2
  cat "$work/delete.json"
  echo
  if [ "$code" -eq 0 ] && succeeded "$work/delete.json"; then
    echo "Deleted ${site}/${channel}."
    continue
  fi
  list_code=0
  "${FIREBASE[@]}" hosting:channel:list --site "$site" --project "$PROJECT_ID" --json \
    >"$work/list.json" 2>"$work/list.log" || list_code=$?
  cat "$work/list.log" >&2
  if [ "$list_code" -eq 0 ] && succeeded "$work/list.json" &&
    jq -e --arg c "$channel" '
      (.result.channels | type) == "array"
      and all(.result.channels[]; .name | endswith("/channels/" + $c) | not)' \
      "$work/list.json" >/dev/null 2>&1; then
    echo "${site}/${channel} does not exist; nothing to delete."
    continue
  fi
  echo "::error title=Firebase preview cleanup failed::${site}/${channel}: delete exit ${code}, and the channel list does not show that the channel is gone (exit ${list_code})"
  failed=1
done
exit "$failed"
