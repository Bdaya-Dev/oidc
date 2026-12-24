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

dart run "$here/screenshot_idp.dart" --port "$port" \
  --capture-command "bash $here/capture_screenshot.sh" >"$out.idp.log" 2>&1 &
idp=$!
trap 'kill "$idp" 2>/dev/null || true' EXIT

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
echo "--- provider log ---"
cat "$out.idp.log"
if [ "$rc" -ne 0 ]; then
  exit "$rc"
fi
exit "$missing"
