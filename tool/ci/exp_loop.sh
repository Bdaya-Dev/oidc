#!/usr/bin/env bash
# EXPERIMENT ONLY (exp/** branches). Repeats `dart test` for the given
# packages N times under one variant and records, per run: exit code, wall
# time, loader-drop count, and whether the process outlived its own summary.
# usage: exp_loop.sh <iterations> <variant> <pkg>...
set -u
n=$1; variant=$2; shift 2
root="$(pwd)"
out="${EXP_OUT:-/tmp/exp}"
mkdir -p "$out"
vm=()
case "$variant" in
  cov) args=(--coverage=coverage/vm) ;;
  cov-j1) args=(--coverage=coverage/vm --concurrency=1) ;;
  cov-nodds) vm=(--no-dds); args=(--coverage=coverage/vm) ;;
  nocov) args=() ;;
  *) echo "unknown variant $variant" >&2; exit 2 ;;
esac
sig='Connection closed before full header|Connection reset by peer|Service connection disposed'
for i in $(seq 1 "$n"); do
  for pkg in "$@"; do
    log="$out/${variant}_${pkg}_${i}.log"
    start=$(date +%s)
    ( cd "$root/packages/$pkg" && rm -rf coverage && exec dart "${vm[@]}" test "${args[@]}" --chain-stack-traces -r expanded ) >"$log" 2>&1 &
    pid=$!
    summary_at=""
    hang=0
    while kill -0 "$pid" 2>/dev/null; do
      now=$(date +%s)
      if [ -z "$summary_at" ] && grep -qE 'All tests passed!|Some tests failed\.|No tests ran' "$log"; then
        summary_at=$now
      fi
      if [ -n "$summary_at" ] && [ $((now - summary_at)) -ge 45 ]; then
        hang=1
        {
          echo "=== post-summary hang diagnostics (pid $pid) ==="
          pgrep -P "$pid" -a || true
          for p in $pid $(pgrep -P "$pid"); do
            echo "--- /proc/$p/status"; grep -E 'Name|State|Threads|VmRSS' "/proc/$p/status" 2>/dev/null
          done
          echo "--- sockets"; ss -tanp 2>/dev/null | grep -E "pid=($pid|$(pgrep -P "$pid" | paste -sd'|'))," || true
        } >>"$log" 2>&1
        pkill -KILL -P "$pid"; kill -KILL "$pid" 2>/dev/null
        break
      fi
      if [ $((now - start)) -ge 420 ]; then
        echo "=== iteration timeout ===" >>"$log"
        pkill -KILL -P "$pid"; kill -KILL "$pid" 2>/dev/null
        break
      fi
      sleep 1
    done
    wait "$pid" 2>/dev/null
    rc=$?
    el=$(( $(date +%s) - start ))
    drops=$(grep -cE "$sig" "$log")
    echo "RESULT variant=$variant pkg=$pkg iter=$i rc=$rc wall=${el}s drops=$drops post_summary_hang=$hang" | tee -a "$out/summary.txt"
  done
done
