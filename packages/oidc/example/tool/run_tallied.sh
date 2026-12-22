#!/usr/bin/env bash
# Runs one test command and fails unless the run provably completed.
#
#   tool/run_tallied.sh flutter <min-tests> <report.json> -- flutter test <args>
#   tool/run_tallied.sh patrol  <min-tests> <output.log>  -- patrol_plus test <args>
#
# flutter: appends `--file-reporter json:<report.json>` and checks it with
#   tool/flutter_test_tally.dart (a "done" event, every started test finished).
# patrol: tees the output to <output.log> and checks it with
#   tool/patrol_tally.dart (a complete summary whose buckets add up).
#
# Exit status: the command's own status if non-zero, else 1 when the tally
# fails, else 0. A TERM/INT/HUP delivered to this script exits 143 once the
# running command returns, so a cancelled step can't fall through to a pass.
# `flutter test` itself exits 0 when killed, which is why the tally exists.
#
# Must run with macOS's bash 3.2: no `wait -n`, no `${var,,}`, no mapfile.
set -uo pipefail

if [ "$#" -lt 5 ] || [ "$4" != "--" ]; then
  echo "usage: $0 flutter|patrol <min-tests> <report> -- <command...>" >&2
  exit 64
fi
kind="$1"
min="$2"
report="$3"
shift 4

here="$(cd "$(dirname "$0")" && pwd)"
dart_bin="${RUN_TALLIED_DART:-dart}"

interrupted=""
trap 'interrupted=1' TERM INT HUP

mkdir -p "$(dirname "$report")"
rm -f "$report"

case "$kind" in
  flutter)
    "$@" --file-reporter "json:$report"
    rc=$?
    tally="$here/flutter_test_tally.dart"
    ;;
  patrol)
    "$@" 2>&1 | tee "$report"
    rc=${PIPESTATUS[0]}
    tally="$here/patrol_tally.dart"
    ;;
  *)
    echo "unknown kind '$kind' (expected flutter or patrol)" >&2
    exit 64
    ;;
esac

if [ -n "$interrupted" ]; then
  echo "::error::$kind run was interrupted by a signal (command exit status $rc); failing the step."
  exit 143
fi

"$dart_bin" run "$tally" "$report" --minimum-tests "$min"
tally_rc=$?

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
