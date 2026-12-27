#!/usr/bin/env bash
# Runs `dart test` for the given packages one after another, each under its own
# `timeout`, and fails at the end with the list of packages that failed.
#
# Each package has its own bound, a package that fails or times out is recorded
# rather than aborting the loop, and every package's exit code is reported.
#
# Coverage runs use `dart --no-dds test`. With `--coverage`, the runner turns on
# its own VM service and opens a websocket to it for every suite it loads and
# again for every suite's coverage. By default the VM also starts DDS, and from
# then on the VM service answers each websocket request with a keep-alive
# `303 See Other` to DDS and closes the socket. dart:io's HttpClient puts that
# socket back in its pool, so a second connect made in the same moment can pick
# it up and get "Connection reset by peer" or "Connection closed before full
# header was received". The suite then fails to load, and test_core 0.6.20
# leaves its isolate running, so `dart test` never exits (fixed in test_core
# 0.6.22, which flutter_test's test_api pin keeps out of this workspace). The
# tests need no DDS, and without it the VM service upgrades the websocket
# directly.
#
# Usage: tool/ci/run_vm_tests.sh <package>...   (names under packages/)
# Env:   TARGET_DART_SDK=min  skips coverage collection (as the old melos
#                             script did); anything else collects it.
#        PACKAGE_TIMEOUT      per-package bound in seconds (default 480).
set -uo pipefail

if [ "$#" -eq 0 ]; then
  echo "usage: $0 <package>..." >&2
  exit 2
fi

root="$(pwd)"
per_package_timeout="${PACKAGE_TIMEOUT:-480}"
vm_args=()
coverage_args=()
if [ "${TARGET_DART_SDK:-}" != "min" ]; then
  vm_args=(--no-dds)
  coverage_args=(--coverage=coverage/vm)
fi

# Memory sampler: peak used memory and lowest available memory over the whole
# run, so a drop can be compared against actual pressure.
mem_log="$(mktemp)"
(
  while true; do
    echo "$(free -m | awk '/Mem:/{print $3, $7}')"
    sleep 2
  done
) >"$mem_log" 2>&1 &
sampler_pid=$!

failed=()
summary=()
for pkg in "$@"; do
  dir="$root/packages/$pkg"
  if [ ! -d "$dir/test" ]; then
    echo "::error::packages/$pkg has no test directory"
    failed+=("$pkg(missing)")
    continue
  fi
  echo "::group::dart test $pkg"
  start="$(date +%s)"
  (
    cd "$dir" || exit 97
    # `timeout` wraps `dart` itself, not /usr/bin/time: wrapped the other way
    # round, the TERM goes to `time`, and `dart test` (which handles SIGTERM)
    # can outlive it as an orphan competing with the next package. -k escalates
    # to KILL if `dart` ignores the TERM.
    /usr/bin/time -f "[time] $pkg %e s wall, %M KB max RSS (largest process)" \
      timeout -k 10 "$per_package_timeout" \
      dart "${vm_args[@]}" test "${coverage_args[@]}" --chain-stack-traces \
        --file-reporter json:build/test-reports/vm.json
  )
  rc=$?
  elapsed=$(($(date +%s) - start))
  echo "::endgroup::"
  summary+=("$pkg rc=$rc ${elapsed}s")
  if [ "$rc" -ne 0 ]; then
    if [ "$rc" -eq 124 ]; then
      echo "::error::packages/$pkg timed out after ${per_package_timeout}s (rc=124)"
    elif [ "$rc" -eq 137 ]; then
      echo "::error::packages/$pkg was killed (rc=137): ignored the timeout TERM and got KILL, or was OOM-killed"
    else
      echo "::error::packages/$pkg failed (rc=$rc)"
    fi
    failed+=("$pkg(rc=$rc)")
  fi
done

kill "$sampler_pid" 2>/dev/null
wait "$sampler_pid" 2>/dev/null
echo "--- per-package results ---"
printf '%s\n' "${summary[@]}"
awk '{ if ($1>m) m=$1; if (n==0||$2<a) a=$2; n++ } END { print "[mem] samples=" n " peak_used_MB=" m " min_available_MB=" a }' "$mem_log"
rm -f "$mem_log"

if [ "${#failed[@]}" -ne 0 ]; then
  echo "::error::VM tests failed for: ${failed[*]}"
  exit 1
fi
