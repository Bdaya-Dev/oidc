#!/usr/bin/env bash
# Runs `dart test` for the given packages one after another, each under its own
# `timeout`, and fails at the end with the list of packages that failed.
#
# Why this is not `melos exec`: a dropped VM-service websocket under
# `dart test --coverage` ("Connection reset by peer") used to leave melos's exec
# wrapper hanging after every package had already printed its summary, which
# stalled the whole job until its timeout and buried the other packages'
# results. Here each package has its own bound, a package that fails or times
# out is recorded rather than aborting the loop, and every package's exit code
# is reported.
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
coverage_args=()
if [ "${TARGET_DART_SDK:-}" != "min" ]; then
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
      dart test "${coverage_args[@]}" --chain-stack-traces \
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
