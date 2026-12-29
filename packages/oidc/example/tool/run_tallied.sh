#!/usr/bin/env bash
# Runs one test command and fails unless the run provably completed.
#
#   tool/run_tallied.sh json   <min-tests> <report.json> [options] -- flutter test <args>
#   tool/run_tallied.sh patrol <leg> <output.log> --expectations <json> \
#     -- patrol_plus test <args>
#   tool/run_tallied.sh xcresult <leg> <output.log> --xcresult-dir <dir> \
#     --expectations <json> -- patrol_plus test <args>
#
# json: appends `--file-reporter json:<report.json>` and checks it with
#   tool/test_json_tally.dart (a "done" event, every started test finished).
#   Any runner that writes package:test's JSON reporter works.
# patrol: tees the output to <output.log>, appends
#   `--results-json <output.log>.results.json` and checks that file with
#   tool/patrol_tally.dart against leg <leg> of <json> (exactly the leg's number
#   of tests, none failed or unfinished, and no skip the leg doesn't allow). A
#   run that writes no file fails. <leg> takes the place of <min-tests>.
# xcresult: tees the output to <output.log> and checks the one .xcresult
#   bundle the run wrote to <dir> against leg <leg> of <json> with
#   tool/xcresult_tally.dart (the expected number of tests ran, every one
#   passed or is an allowlisted skip), writing <output.log>.xcresult-tally.json
#   on every outcome. <leg> takes the place of <min-tests>. Bundles already in
#   <dir> before the run are listed first and never count. For iOS patrol
#   runs: patrol's own summary comes from a log stream that drops lines (see
#   tool/xcresult_tally.dart).
#
# Exit status: the command's own status if non-zero, else 1 when the tally
# fails, else 0. A TERM/INT/HUP delivered to this script exits 143 once the
# running command returns, so a cancelled step can't fall through to a pass.
# `flutter test` itself exits 0 when killed, which is why the tally exists.
#
# --expectations <json> is required for patrol and xcresult and only allowed
# there. --xcresult-dir <dir> is required for xcresult and only allowed there.
#
# Options, json only, all off by default:
#   --first-suite-timeout <seconds>  fail with status 124 when no suite has
#     started (no `group` event in the report, checked by
#     tool/test_json_first_group.dart) within that many seconds of starting
#     the command, and stop the command. A browser that never loads the test
#     runner's page otherwise waits for the whole step timeout.
#   --output-log <file>  also write the command's output to <file>.
#   --stall-snapshot <file> --stall-pattern <pattern>  on a stall, write
#     `pgrep -a -f <pattern>` (Linux procps) to <file> before the command is
#     stopped.
#
# Must run with macOS's bash 3.2: no `wait -n`, no `${var,,}`, no mapfile.
set -uo pipefail

usage() {
  echo "usage: $0 json <min-tests>|patrol <leg>|xcresult <leg> <report> [options] -- <command...>" >&2
  exit 64
}
if [ "$#" -lt 5 ]; then
  usage
fi
kind="$1"
min="$2"
report="$3"
shift 3

first_suite_timeout=""
output_log=""
stall_snapshot=""
stall_pattern=""
xcresult_dir=""
expectations=""
while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
  if [ "$#" -lt 2 ]; then
    usage
  fi
  case "$1" in
    --first-suite-timeout) first_suite_timeout="$2" ;;
    --output-log) output_log="$2" ;;
    --stall-snapshot) stall_snapshot="$2" ;;
    --stall-pattern) stall_pattern="$2" ;;
    --xcresult-dir) xcresult_dir="$2" ;;
    --expectations) expectations="$2" ;;
    *) usage ;;
  esac
  shift 2
done
if [ "$#" -lt 2 ] || [ "$1" != "--" ]; then
  usage
fi
shift
if [ "$kind" != json ] && { [ -n "$first_suite_timeout" ] || [ -n "$output_log" ] || [ -n "$stall_snapshot" ]; }; then
  echo "the options are only supported for json" >&2
  exit 64
fi
if [ "$kind" = xcresult ] && { [ -z "$xcresult_dir" ] || [ -z "$expectations" ]; }; then
  echo "xcresult needs --xcresult-dir and --expectations" >&2
  exit 64
fi
if [ "$kind" != xcresult ] && [ -n "$xcresult_dir" ]; then
  echo "--xcresult-dir is only supported for xcresult" >&2
  exit 64
fi
if [ "$kind" = patrol ] && [ -z "$expectations" ]; then
  echo "patrol needs --expectations" >&2
  exit 64
fi
if [ "$kind" = json ] && [ -n "$expectations" ]; then
  echo "--expectations is only supported for patrol and xcresult" >&2
  exit 64
fi
case "$first_suite_timeout" in
  "" | *[!0-9]*)
    if [ -n "$first_suite_timeout" ]; then
      echo "--first-suite-timeout needs a whole number of seconds" >&2
      exit 64
    fi
    ;;
esac

here="$(cd "$(dirname "$0")" && pwd)"

interrupted=""
trap 'interrupted=1' TERM INT HUP

mkdir -p "$(dirname "$report")"
rm -f "$report"

stalled=""

# Sends TERM to pid $1, then KILL if it is still running 15s later.
stop_pid() {
  if kill -TERM "$1" 2>/dev/null; then
    waited=0
    while kill -0 "$1" 2>/dev/null && [ "$waited" -lt 15 ]; do
      sleep 1
      waited=$((waited + 1))
    done
    if kill -0 "$1" 2>/dev/null; then
      kill -KILL "$1" 2>/dev/null
    fi
  fi
}

# Writes `pgrep -a -f $stall_pattern` to $stall_snapshot. pgrep exits 1 when
# nothing matches, which is a valid snapshot; anything above 1 is an error.
snapshot_processes() {
  if [ -z "$stall_snapshot" ] || [ -z "$stall_pattern" ]; then
    return 0
  fi
  mkdir -p "$(dirname "$stall_snapshot")" || return 1
  pgrep -a -f "$stall_pattern" > "$stall_snapshot"
  pgrep_rc=$?
  if [ "$pgrep_rc" -eq 1 ]; then
    echo "no process matched '$stall_pattern'" > "$stall_snapshot"
  elif [ "$pgrep_rc" -ne 0 ]; then
    echo "::warning::pgrep exited with status $pgrep_rc; no process snapshot"
    return 1
  fi
  echo "process snapshot ('$stall_pattern'):"
  cat "$stall_snapshot"
}

# Runs "$@" in the background, watched by test_json_first_group.dart when a
# first-suite timeout is set, and sets rc. Sets stalled when no suite started
# in time.
run_json_watched() {
  if [ -n "$output_log" ]; then
    mkdir -p "$(dirname "$output_log")" || return 1
    "$@" --file-reporter "json:$report" > >(tee "$output_log") 2>&1 &
  else
    "$@" --file-reporter "json:$report" &
  fi
  cmd_pid=$!
  watch_pid=""
  if [ -n "$first_suite_timeout" ]; then
    dart "$here/test_json_first_group.dart" "$report" \
      --timeout-seconds "$first_suite_timeout" &
    watch_pid=$!
  fi
  while kill -0 "$cmd_pid" 2>/dev/null && [ -z "$interrupted" ]; do
    if [ -n "$watch_pid" ] && ! kill -0 "$watch_pid" 2>/dev/null; then
      wait "$watch_pid"
      watch_rc=$?
      watch_pid=""
      if [ "$watch_rc" -eq 3 ]; then
        stalled=1
        snapshot_processes
        break
      elif [ "$watch_rc" -ne 0 ]; then
        echo "::error::the first-suite watchdog exited with status $watch_rc; stopping the run."
        stalled=1
        break
      fi
    fi
    sleep 1
  done
  if [ -n "$stalled" ] || [ -n "$interrupted" ]; then
    stop_pid "$cmd_pid"
  fi
  if [ -n "$watch_pid" ]; then
    stop_pid "$watch_pid"
    wait "$watch_pid"
  fi
  wait "$cmd_pid"
  rc=$?
}

case "$kind" in
  json)
    if [ -n "$first_suite_timeout" ] || [ -n "$output_log" ]; then
      run_json_watched "$@"
      watched_rc=$?
      if [ "$watched_rc" -ne 0 ]; then
        echo "::error::could not create the directory for $output_log"
        exit "$watched_rc"
      fi
    else
      "$@" --file-reporter "json:$report"
      rc=$?
    fi
    tally="$here/test_json_tally.dart"
    ;;
  patrol)
    results="$report.results.json"
    rm -f "$results"
    "$@" --results-json "$results" 2>&1 | tee "$report"
    rc=${PIPESTATUS[0]}
    tally="$here/patrol_tally.dart"
    ;;
  xcresult)
    # The bundles already in the directory, by name, so one left by an earlier
    # run can't stand in for this one. Names, not mtimes: a bundle written in
    # the same timestamp tick as a marker file can't be told apart from it.
    preexisting="$(mktemp)"
    if [ -d "$xcresult_dir" ]; then
      (cd "$xcresult_dir" && for b in *.xcresult; do
        if [ -e "$b" ]; then echo "$b"; fi
      done) > "$preexisting"
    fi
    "$@" 2>&1 | tee "$report"
    rc=${PIPESTATUS[0]}
    tally="$here/xcresult_tally.dart"
    ;;
  *)
    echo "unknown kind '$kind' (expected json, patrol or xcresult)" >&2
    exit 64
    ;;
esac

if [ -n "$interrupted" ]; then
  echo "::error::$kind run was interrupted by a signal (command exit status $rc); failing the step."
  exit 143
fi
if [ -n "$stalled" ]; then
  echo "::error::no test suite started within ${first_suite_timeout}s; stopped the run (command exit status $rc)."
  exit 124
fi

if [ "$kind" = xcresult ]; then
  dart run "$tally" --bundle-dir "$xcresult_dir" --preexisting "$preexisting" \
    --expectations "$expectations" --leg "$min" \
    --json-out "$report.xcresult-tally.json"
  tally_rc=$?
  rm -f "$preexisting"
elif [ "$kind" = patrol ]; then
  dart run "$tally" "$results" --expectations "$expectations" --leg "$min"
  tally_rc=$?
else
  dart run "$tally" "$report" --minimum-tests "$min"
  tally_rc=$?
fi

if [ -n "$interrupted" ]; then
  echo "::error::$kind run was interrupted by a signal; failing the step."
  exit 143
fi
if [ "$rc" -ne 0 ]; then
  echo "$kind command exited with status $rc."
  exit "$rc"
fi
if [ "$tally_rc" -ne 0 ]; then
  echo "::error::$kind command exited 0 but the run did not complete (see the tally above)."
  exit 1
fi
