#!/usr/bin/env bash
# Runs one platform's screenshot capture: starts the throwaway provider with the
# capture hook, runs the given command (the Patrol test), stops the provider and
# fails unless all three shots exist.
#
#   tool/run_screenshots.sh <linux|windows|android|ios> <out-dir> -- <command...>
#
# The provider listens on 127.0.0.1:8765; the command must be built with
# --dart-define=OIDC_ISSUER=http://127.0.0.1:8765.
set -uo pipefail

if [ "$#" -lt 4 ] || [ "$3" != "--" ]; then
  echo "usage: $0 <platform> <out-dir> -- <command...>" >&2
  exit 64
fi
platform="$1"
out="$2"
shift 3

port=8765
here="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
export CAPTURE_PLATFORM="$platform" CAPTURE_DIR="$out"
# Only this run's pictures count: an earlier run's must not stand in for one
# that was not taken now.
failed_capture="$out.capture-failed"
rm -f "$out/sign-in.png" "$out/provider-page.png" "$out/signed-in.png" \
  "$failed_capture"

# The provider is a native program: on Windows a bare "bash" there is WSL's, not
# the Git Bash running this script, so hand it full paths.
shell="$BASH"
capture="$here/capture_screenshot.sh"
failure_file="$failed_capture"
if command -v cygpath >/dev/null 2>&1; then
  shell="$(cygpath -m "$BASH")"
  capture="$(cygpath -m "$capture")"
  failure_file="$(cygpath -m "$failed_capture")"
fi

# The Patrol CLI only bundles tests from patrol_test/ (see the test's header).
test_copy="$here/../patrol_test/screenshots_test.dart"
cp "$here/../screenshots/screenshots_test.dart" "$test_copy"
idp=""
cleanup() {
  rm -f "$test_copy"
  if [ -n "$idp" ]; then
    kill "$idp"
  fi
}
trap cleanup EXIT

dart run "$here/screenshot_idp.dart" --port "$port" \
  --capture-shell "$shell" --capture-script "$capture" \
  --failure-file "$failure_file" >"$out.idp.log" 2>&1 &
idp=$!

up=""
for _ in $(seq 1 90); do
  if curl -fs "http://127.0.0.1:$port/.well-known/openid-configuration" >/dev/null; then
    up=1
    break
  fi
  sleep 1
done
if [ -z "$up" ]; then
  echo "::error::the screenshot provider did not start"
  cat "$out.idp.log"
  exit 1
fi

"$@"
rc=$?

missing=0
for shot in sign-in provider-page signed-in; do
  if [ ! -s "$out/$shot.png" ]; then
    echo "::error::no $shot.png was captured"
    missing=1
  fi
done
# The provider takes provider-page on its own, so no request reports its
# failure; a partial file would pass the check above.
if [ -e "$failed_capture" ]; then
  echo "::error::a capture command failed: $(cat "$failed_capture")"
  missing=1
fi
echo "--- provider log ---"
cat "$out.idp.log"
if [ "$rc" -ne 0 ]; then
  exit "$rc"
fi
exit "$missing"
