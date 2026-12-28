#!/usr/bin/env bash
# Keeps WebKit's own page-load and network lines of a failed run, read back
# from the simulator's persisted log into <dir>/webkit.log.gz. They say whether
# a sign-in sheet's page was requested, committed, finished or failed. Nothing
# is written when the tests passed and no sheet scenario left a run open.
#
# Usage: ios_webkit_log.sh <dir> <simulator udid> <tests outcome> <sheet check outcome>
# The outcomes are GitHub step outcomes. <dir>/ios-sheet-runs.json, the verdict
# of tool/ios_sheet_runs.dart, says whether a run was left open.
set -euo pipefail

if [ "$#" -ne 4 ]; then
  echo "usage: $0 <dir> <udid> <tests outcome> <sheet check outcome>" >&2
  exit 64
fi
dir="$1"
udid="$2"

open_run() {
  [ -f "$dir/ios-sheet-runs.json" ] &&
    python3 -c 'import json, sys
sys.exit(0 if json.load(open(sys.argv[1])).get("simulator_stalls") else 1)' \
      "$dir/ios-sheet-runs.json"
}

if [ "$3" != failure ] && [ "$4" != failure ] && ! open_run; then
  exit 0
fi

# Named messages only, never a whole subsystem: page loads in the sheet's UI
# process, web process launches and ends, and the network process's lines for
# main resources.
ui=''
for name in \
  'WebPageProxy::loadRequest' \
  'WebPageProxy::didStartProvisionalLoadForFrame' \
  'WebPageProxy::didFailProvisionalLoadForFrame' \
  'WebPageProxy::didCommitLoadForFrame' \
  'WebPageProxy::didFinishLoadForFrame' \
  'WebPageProxy::didFailLoadForFrame' \
  'WebPageProxy::processDidTerminate' \
  'WebProcessProxy::didFinishLaunching' \
  'WebProcessProxy::processDidTerminateOrFailedToLaunch'; do
  ui="$ui${ui:+ OR }eventMessage CONTAINS \"$name\""
done
net=''
for name in startNetworkLoad willSendRedirectedRequest didReceiveResponse \
  didFinishLoading didFailLoading; do
  net="$net${net:+ OR }eventMessage CONTAINS \"NetworkResourceLoader::$name\""
done
predicate="$ui OR (eventMessage CONTAINS \"isMainResource=1\" AND ($net))"

# Diagnostics must not change the job's verdict, so a failed read is a warning.
if ! xcrun simctl spawn "$udid" log show --style compact --last 2h \
  --predicate "$predicate" > "$dir/webkit.log"; then
  echo "::warning::could not read WebKit's lines from the simulator's log"
fi
# The newest lines: the failure is near the end of the run.
tail -n 4000 "$dir/webkit.log" | gzip -9 > "$dir/webkit.log.gz"
rm "$dir/webkit.log"
# `log show` prints a column header even when nothing matches, so only the
# lines that start with a date are WebKit's.
count="$(gzip -dc "$dir/webkit.log.gz" |
  awk '/^[0-9][0-9][0-9][0-9]-/ { n++ } END { print n + 0 }')"
if [ "$count" -eq 0 ]; then
  echo "::warning::the simulator's log holds none of WebKit's named lines"
else
  echo "WebKit lines kept: $count"
fi
