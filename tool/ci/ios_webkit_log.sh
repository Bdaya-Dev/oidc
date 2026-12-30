#!/usr/bin/env bash
# Reads what WebKit wrote to the simulator's persisted log.
#
# <dir>/webkit-gpu.json, for every run: how often WebKit's GPU process ended, by
# reason. After three crashes or hangs within 30 seconds WebKit ends every web
# page, and a sign-in sheet that is open then has to load again.
#
# <dir>/webkit.log.gz, for a run whose browser had trouble: the page-load,
# network and GPU process lines themselves. They say whether a sheet's page was
# requested, committed, finished or failed. It is written when the tests or the
# sheet check failed, a sheet scenario left a run open, or a module or scenario
# ran again because its page got lost.
#
# Usage: ios_webkit_log.sh <dir> <simulator udid> <tests outcome> <sheet check outcome>
# The outcomes are GitHub step outcomes. The rest comes from the reports of
# tool/ios_sheet_runs.dart (<dir>/ios-sheet-runs.json) and
# tool/conformance_reruns.dart (<dir>/conformance-reruns.json).
set -euo pipefail

if [ "$#" -ne 4 ]; then
  echo "usage: $0 <dir> <udid> <tests outcome> <sheet check outcome>" >&2
  exit 64
fi
dir="$1"
udid="$2"

# One line per process pool when the GPU process ends (WebProcessPool.cpp), so
# each process counts once. `log show` ends its ndjson with a "finished" line;
# without it nothing says that zero ends is the whole answer. Diagnostics must
# not change the job's verdict: a failed read is a warning, here and below.
if xcrun simctl spawn "$udid" log show --style ndjson --last 2h \
  --predicate 'eventMessage CONTAINS "WebProcessPool::gpuProcessDidExit: PID="' |
  python3 -c 'import collections, json, re, sys
exits = set()
finished = False
for line in sys.stdin:
    if line.startswith("{"):
        entry = json.loads(line)
        finished = finished or "finished" in entry
        exits.update(re.findall(r"PID=(\d+), reason=(\w+)", entry.get("eventMessage", "")))
if not finished:
    sys.exit("log show did not finish")
reasons = collections.Counter(reason for _, reason in exits)
print(json.dumps({"schema": "oidc.webkit_gpu/1", "exits": reasons}))' \
    > "$dir/webkit-gpu.json"; then
  echo "WebKit GPU process ends: $(cat "$dir/webkit-gpu.json")"
else
  rm -f "$dir/webkit-gpu.json"
  echo "::warning::could not count the ends of WebKit's GPU process"
fi

page_lost() {
  python3 -c 'import json, os, sys
def report(name):
    path = os.path.join(sys.argv[1], name)
    return json.load(open(path)) if os.path.exists(path) else {}
reruns = report("conformance-reruns.json")
sys.exit(0 if report("ios-sheet-runs.json").get("simulator_stalls")
         or reruns.get("reruns") or reruns.get("sign_out_repeats") else 1)' "$dir"
}

if [ "$3" != failure ] && [ "$4" != failure ] && ! page_lost; then
  exit 0
fi

# Named messages only, never a whole subsystem: page loads in the sheet's UI
# process, web and GPU process launches and ends, the network process's lines
# for main resources, and why the system says the GPU process ended.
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
  'WebProcessProxy::processDidTerminateOrFailedToLaunch' \
  'WebProcessPool::gpuProcessDidExit' \
  'GPUProcessProxy::didFinishLaunching' \
  'GPUProcessProxy::didBecomeUnresponsive' \
  'GPUProcessProxy::childConnectionDidBecomeUnresponsive' \
  'GPUProcessProxy::gpuProcessExited'; do
  ui="$ui${ui:+ OR }eventMessage CONTAINS \"$name\""
done
net=''
for name in startNetworkLoad willSendRedirectedRequest didReceiveResponse \
  didFinishLoading didFailLoading; do
  net="$net${net:+ OR }eventMessage CONTAINS \"NetworkResourceLoader::$name\""
done
gpu=''
for name in 'Terminating with context' 'termination reported by launchd' \
  'exited with context'; do
  gpu="$gpu${gpu:+ OR }eventMessage CONTAINS \"$name\""
done
predicate="$ui OR (eventMessage CONTAINS \"isMainResource=1\" AND ($net))"
predicate="$predicate OR (process == \"runningboardd\" AND eventMessage CONTAINS \"com.apple.WebKit.GPU\" AND ($gpu))"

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
